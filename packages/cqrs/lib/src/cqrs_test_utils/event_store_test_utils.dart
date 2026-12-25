import 'package:cqrs/src/cqrs/command/stored_command.dart';
import 'package:cqrs/src/cqrs/event_store/event_store.dart';
import 'package:cqrs/src/cqrs/log_filter.dart';

abstract final class EventStoreTestUtils {
  static Future<int> getEventCount(EventStore eventStore) async =>
      (await eventStore.getLogPosition(const LogFilter.all())) + 1;

  static Future<int> getCommandCount(EventStoreReplication eventStore) async {
    final state = await eventStore.getState();
    return state.lastCommandLogPosition + 1;
  }

  /// Extracts the fields of a stored command for deep equality assertions.
  static Map<String, Object?>? commandFields(StoredCommand? command) {
    if (command == null) return null;
    return {
      'commandId': command.commandId,
      'dependency': command.dependency,
      'occuredAt': command.occuredAt.toUtc(),
      'events': [
        for (final event in command.events)
          {
            'streamPath': event.streamPath,
            'kind': event.encodedEvent.kind,
            'bytes': event.encodedEvent.bytes,
            'occuredAt': event.occuredAt.toUtc(),
          },
      ],
      'blobs': [
        for (final blob in command.blobs) (blob.runtimeType, blob.blobId),
      ],
    };
  }
}
