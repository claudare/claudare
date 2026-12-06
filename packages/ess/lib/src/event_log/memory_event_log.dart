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
  Future<int> save(ReplicatedEvent event) async {
    final id = (event.id.actor, event.id.sequence);
    if (event.id.sequence < 1 || !_ids.add(id)) {
      throw Exception('Invalid event sequence');
    }
    final position = _events.length + 1;
    _events.add(
      StoredEvent(
        position: position,
        id: event.id,
        dep: event.dep.clone(),
        bytes: Uint8List.fromList(event.bytes),
      ),
    );
    return position;
  }

  @override
  Future<void> reset() async {
    _events.clear();
    _ids.clear();
  }

  @override
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize) async {
    final page = _events
        .where((event) => event.position > cursor)
        .take(pageSize)
        .map(_copy)
        .toList();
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
