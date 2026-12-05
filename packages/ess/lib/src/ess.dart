import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:mutex/mutex.dart';

class ReadResult<T> {
  final List<T> data;
  final int cursor; // aka position

  new(this.data, this.cursor);
}

abstract interface class Codec<T> {
  T decode(Uint8List bytes);
  Uint8List encode(T event);
}

class StoredEvent {
  final int position;
  final EventId id;
  final Dvv dep;
  final Uint8List bytes;

  new({
    required this.position,
    required this.id,
    required this.dep,
    required this.bytes,
  });
}

class ReplicatedEvent {
  final EventId id;
  final Dvv dep;
  final Uint8List bytes;

  new({required this.id, required this.dep, required this.bytes});
}

class RuntimeEvent<T> {
  final EventId id;
  final Dvv dep;
  final T event;

  new({required this.id, required this.dep, required this.event});
}

abstract interface class Storage {
  Future<void> save(StoredEvent event);

  /// Reads events in ascending position order, strictly after [cursor].
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize);

  /// Returns events for replication greater then (not including) the peers
  /// [Dvv]. Events returned are ordered ascending by position.
  Future<List<ReplicatedEvent>> getReplicationEvents(Dvv fromDvv, int pageSize);
}

abstract interface class State<T> {
  /// Event is applied on success. Changes rolled back on failure
  void apply(RuntimeEvent<T> event);
}

/// This is used to create the state.
/// In the future, this could give the serialized state actually :)
abstract interface class StateFactory<T> {
  State<T> create();
}

class EventId {
  final PublicKey actor;
  final int sequence;

  new(this.actor, this.sequence);
}

/// Dotted Version Vector
class Dvv {
  final Map<PublicKey, int> value;

  const new(this.value);

  new zero() : this({});

  bool doesDominate(Dvv other) {
    return other.value.entries.every(
      (entry) => getSequence(entry.key) >= entry.value,
    );
  }

  int getSequence(PublicKey actor) {
    if (value[actor] == null) {
      return 0;
    }
    return value[actor]!;
  }

  bool canApply(EventId id, Dvv other) {
    final sequence = getSequence(id.actor);
    if (id.sequence != sequence + 1) {
      // out of order
      return false;
    }
    // also we need to have all of the dependencies
    return doesDominate(other);
  }

  Dvv clone() {
    return Dvv(Map.of(value));
  }

  Dvv cloneNext(PublicKey actor) {
    final next = clone();
    if (next.value[actor] == null) {
      next.value[actor] = 1;
    } else {
      next.value[actor] = next.value[actor]! + 1;
    }
    return next;
  }
}

class ChangeNotification {
  final bool isLocal;
  final int position;

  new({required this.isLocal, required this.position});
}

abstract interface class LocalEss<T> {
  /// Triggers when the state changes.
  Stream<void> get changes;

  /// Adds event to the stream.
  Future<void> add(T event);

  /// Returns the latest value of the state. It will be upto-date.
  Future<State<T>> latest();

  /// Returns the value at the state as it is now.
  /// Be careful when using this. The state could have been reset due to an
  /// error.
  /// Maybe this could be removed.
  State<T> immediateValue();
}

abstract interface class ReplicationEss {
  /// Triggers when changes may need to be synced to the remote peer.
  Stream<void> get replicationChanges;

  /// Current dotted version vector of the local device;
  Dvv get currentDvv;

  /// Adds an event from a remote peer.
  Future<void> addReplicatedEvent(ReplicatedEvent incoming);

  /// Get ordered events to send to the remote peer.
  Future<List<ReplicatedEvent>> getEventsToReplicate(Dvv fromDvv);
}

class Ess<T> implements LocalEss<T>, ReplicationEss {
  final Storage _store;
  final Codec<T> _codec;
  final StateFactory<T> _factory;
  final PublicKey _actor;
  final ReadWriteMutex _mutex = ReadWriteMutex();
  final int _readPageSize;
  final int _replicatePageSize;

  /// Stream of changes. Emits current position of the state.
  final _changes = StreamController<ChangeNotification>.broadcast();

  late State<T> _state;
  late int _position;
  late Dvv _dvv;

  new({
    required this._store,
    required this._codec,
    required this._actor,
    required this._factory,
    this._readPageSize = 20,
    this._replicatePageSize = 20,
  }) {
    _reset();
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<void> get replicationChanges =>
      _changes.stream.where((n) => n.isLocal);

  @override
  Dvv get currentDvv {
    return _dvv.clone();
  }

  @override
  Future<void> add(T event) => _mutex.protectWrite(() async {
    await _catchup();
    final id = EventId(_actor, _dvv.getSequence(_actor) + 1);
    await _append(
      RuntimeEvent(id: id, dep: _dvv.clone(), event: event),
      _codec.encode(event),
      isLocal: true,
    );
  });

  @override
  Future<void> addReplicatedEvent(ReplicatedEvent incoming) =>
      _mutex.protectWrite(() async {
        await _catchup();
        if (!_dvv.canApply(incoming.id, incoming.dep)) {
          throw Exception('Cannot apply peer event');
        }
        await _append(
          RuntimeEvent(
            id: incoming.id,
            dep: incoming.dep.clone(),
            event: _codec.decode(incoming.bytes),
          ),
          incoming.bytes,
          isLocal: false,
        );
      });

  Future<void> _append(
    RuntimeEvent<T> event,
    Uint8List bytes, {
    required bool isLocal,
  }) async {
    final stored = StoredEvent(
      position: _position + 1,
      id: event.id,
      dep: event.dep.clone(),
      bytes: bytes,
    );
    _state.apply(event);
    try {
      await _store.save(stored);
    } catch (_) {
      _reset();
      rethrow;
    }
    _advance(stored);
    _changes.add(ChangeNotification(isLocal: isLocal, position: _position));
  }

  void _advance(StoredEvent event) {
    _position = event.position;
    _dvv.value[event.id.actor] = event.id.sequence;
  }

  @override
  Future<List<ReplicatedEvent>> getEventsToReplicate(Dvv fromDvv) =>
      _mutex.protectRead(() async {
        final candidates = await _store.getReplicationEvents(
          fromDvv,
          _replicatePageSize,
        );
        final peerDvv = fromDvv.clone();
        final batch = <ReplicatedEvent>[];
        for (final candidate in candidates) {
          if (peerDvv.canApply(candidate.id, candidate.dep)) {
            batch.add(candidate);
            peerDvv.value[candidate.id.actor] = candidate.id.sequence;
          }
        }
        return batch;
      });

  void _reset() {
    _position = -1;
    _dvv = Dvv.zero();
    _state = _factory.create();
  }

  @override
  Future<State<T>> latest() => _mutex.protectWrite(() async {
    await _catchup();
    return _state;
  });

  @override
  State<T> immediateValue() {
    return _state;
  }

  Future<void> _catchup() async {
    // read and apply all
    while (true) {
      final page = await _store.readPage(_position, _readPageSize);
      if (page.data.isEmpty) break;
      for (final stored in page.data) {
        _state.apply(
          RuntimeEvent(
            id: stored.id,
            dep: stored.dep.clone(),
            event: _codec.decode(stored.bytes),
          ),
        );
        _advance(stored);
      }
    }
  }
}
