import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:mutex/mutex.dart';

import 'dvv.dart';
import 'event.dart';
import 'event_id.dart';
import 'event_log/event_log.dart';
import 'state.dart';

abstract interface class LocalEss<TEvent, TState extends State<TEvent>> {
  /// Triggers when the state changes.
  Stream<void> get changes;

  /// Adds event to the stream.
  Future<void> add(TEvent event);

  /// Returns the latest value of the state. It will be upto-date.
  Future<TState> latest();

  /// Returns the value at the state as it is now.
  /// Be careful when using this. The state could have been reset due to an
  /// error.
  /// Maybe this could be removed.
  TState immediateValue();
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

class Ess<TEvent, TState extends State<TEvent>>
    implements LocalEss<TEvent, TState>, ReplicationEss {
  final EventLog _store;
  final EventCodec<TEvent> _codec;
  final StateFactory<TEvent, TState> _factory;
  final PublicKey _actor;
  final ReadWriteMutex _mutex = ReadWriteMutex();
  final int _readPageSize;
  final int _replicatePageSize;

  /// Stream of changes. Emits current position of the state.
  final _changes = StreamController<ChangeNotification>.broadcast();

  late TState _state;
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
  Future<void> add(TEvent event) => _mutex.protectWrite(() async {
    await _catchup();
    final id = EventId(_actor, _dvv.getSequence(_actor) + 1);
    await _append(
      EventEnvelope(id: id, dep: _dvv.clone(), event: event),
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
          EventEnvelope(
            id: incoming.id,
            dep: incoming.dep.clone(),
            event: _codec.decode(incoming.bytes),
          ),
          incoming.bytes,
          isLocal: false,
        );
      });

  Future<void> _append(
    EventEnvelope<TEvent> event,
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
    _dvv.setSequence(event.id.actor, event.id.sequence);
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
            peerDvv.setSequence(candidate.id.actor, candidate.id.sequence);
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
  Future<TState> latest() => _mutex.protectWrite(() async {
    await _catchup();
    return _state;
  });

  @override
  TState immediateValue() {
    return _state;
  }

  Future<void> _catchup() async {
    // read and apply all
    while (true) {
      final page = await _store.readPage(_position, _readPageSize);
      if (page.data.isEmpty) break;
      for (final stored in page.data) {
        _state.apply(
          EventEnvelope(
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
