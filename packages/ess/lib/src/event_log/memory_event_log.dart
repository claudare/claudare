import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';

import '../dvv.dart';
import '../event.dart';
import 'event_log.dart';

/// Stores events in memory for the lifetime of this instance.
class MemoryEventLog implements EventLog {
  final _events = <StoredEvent>[];
  final _ids = <(PublicKey, int)>{};

  @override
  Future<void> save(StoredEvent event) async {
    if (event.position != _events.length) {
      throw Exception(
        'Expected position ${_events.length}, got ${event.position}',
      );
    }
    final id = event.id;
    if (id.sequence < 1) {
      throw Exception('Expected a positive event sequence, got ${id.sequence}');
    }
    if (!_ids.add((id.actor, id.sequence))) {
      throw Exception(
        'Duplicate event sequence ${id.sequence} for actor ${id.actor}',
      );
    }
    _events.add(_copy(event));
  }

  @override
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize) async {
    final page = _events.skip(cursor + 1).take(pageSize).map(_copy).toList();
    return ReadResult(page, page.isEmpty ? cursor : page.last.position);
  }

  @override
  Future<List<ReplicatedEvent>> getReplicationEvents(
    Dvv fromDvv,
    int pageSize,
  ) async {
    return _events
        .where((e) => e.id.sequence > fromDvv.getSequence(e.id.actor))
        .take(pageSize)
        .map(
          (e) => ReplicatedEvent(
            id: e.id,
            dep: e.dep.clone(),
            bytes: Uint8List.fromList(e.bytes),
          ),
        )
        .toList();
  }

  StoredEvent _copy(StoredEvent event) => StoredEvent(
    position: event.position,
    id: event.id,
    dep: event.dep.clone(),
    bytes: Uint8List.fromList(event.bytes),
  );
}
