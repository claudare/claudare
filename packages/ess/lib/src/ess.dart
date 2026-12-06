import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:mutex/mutex.dart';

import 'dvv.dart';
import 'event.dart';
import 'event_id.dart';
import 'event_log/event_log.dart';
import 'state.dart';

abstract interface class LocalEss<TEvent, TState extends State<TEvent>> {
  /// The current actor's public key
  PublicKey get actor;

  /// Triggers when the state changes.
  Stream<void> get changes;

  /// Adds event to the stream.
  Future<void> add(TEvent event);

  /// Returns the state after replaying outstanding events.
  /// Take a snapshot of any data that must outlive the read.
  Future<TState> latest();

  /// Clears the event log, state, and version vector, then emits [changes].
  Future<void> reset();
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
  final _mutex = Mutex();
  final int _readPageSize;
  final int _replicatePageSize;

  /// Emits true for local commits and false for replicated commits and resets.
  final _changes = StreamController<bool>.broadcast();

  TState? _state;
  Dvv _dvv = Dvv.zero();

  new({
    required this._store,
    required this._codec,
    required this._actor,
    required this._factory,
    this._readPageSize = 20,
    this._replicatePageSize = 20,
  });

  @override
  PublicKey get actor {
    return _actor;
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<void> get replicationChanges =>
      _changes.stream.where((isLocal) => isLocal);

  @override
  Dvv get currentDvv {
    return _dvv.clone();
  }

  @override
  Future<void> add(TEvent event) => _mutex.protect(() async {
    final state = await _catchup();
    final pending = ReplicatedEvent(
      id: EventId(_actor, _dvv.getSequence(_actor) + 1),
      dep: _dvv.clone(),
      bytes: _codec.encode(event),
    );
    await _append(state, pending, event, isLocal: true);
  });

  @override
  Future<void> addReplicatedEvent(ReplicatedEvent incoming) =>
      _mutex.protect(() async {
        final state = await _catchup();
        if (!_dvv.canApply(incoming.id, incoming.dep)) {
          throw Exception('Cannot apply peer event');
        }
        await _append(
          state,
          incoming,
          _codec.decode(incoming.bytes),
          isLocal: false,
        );
      });

  Future<void> _append(
    TState state,
    ReplicatedEvent pending,
    TEvent event, {
    required bool isLocal,
  }) async {
    await state.apply(
      EventEnvelope(id: pending.id, dep: pending.dep.clone(), event: event),
    );
    try {
      await _store.save(pending);
    } catch (_) {
      _state = null;
      _dvv = Dvv.zero();
      rethrow;
    }
    _dvv.setSequence(pending.id.actor, pending.id.sequence);
    _changes.add(isLocal);
  }

  @override
  Future<List<ReplicatedEvent>> getEventsToReplicate(Dvv fromDvv) async {
    final peerDvv = fromDvv.clone();
    final candidates = await _store.getReplicationEvents(
      peerDvv,
      _replicatePageSize,
    );
    final batch = <ReplicatedEvent>[];
    for (final candidate in candidates) {
      if (peerDvv.canApply(candidate.id, candidate.dep)) {
        batch.add(candidate);
        peerDvv.setSequence(candidate.id.actor, candidate.id.sequence);
      }
    }
    return batch;
  }

  @override
  Future<TState> latest() => _mutex.protect(_catchup);

  @override
  Future<void> reset() => _mutex.protect(() async {
    await _store.reset();
    _state = null;
    _dvv = Dvv.zero();
    _changes.add(false);
  });

  Future<TState> _catchup() async {
    final current = _state;
    if (current != null) return current;

    final state = await _factory.create();
    final dvv = Dvv.zero();
    var cursor = -1;
    while (true) {
      final page = await _store.readPage(cursor, _readPageSize);
      if (page.data.isEmpty) break;
      for (final stored in page.data) {
        await state.apply(
          EventEnvelope(
            id: stored.id,
            dep: stored.dep.clone(),
            event: _codec.decode(stored.bytes),
          ),
        );
        dvv.setSequence(stored.id.actor, stored.id.sequence);
      }
      cursor = page.cursor;
    }
    _state = state;
    _dvv = dvv;
    return state;
  }
}
