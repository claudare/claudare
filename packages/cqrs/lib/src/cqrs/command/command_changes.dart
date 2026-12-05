import 'package:cqrs/src/cqrs/blob_metadata.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';
import 'package:cqrs/src/cqrs/event/event_append.dart';

/// Sent to save a command and its events atomically while respecting
/// concurrency.
class CommandChanges {
  final String actor;
  final CommandDependency dependency;
  final DateTime occuredAt;
  final List<StreamLock> locks;
  final List<EventAppend> events;
  final List<BlobMetadata> blobs;

  const CommandChanges({
    required this.actor,
    required this.dependency,
    required this.occuredAt,
    required this.locks,
    required this.events,
    required this.blobs,
  });

  bool isEmpty() {
    return events.isEmpty && blobs.isEmpty;
  }

  bool isValid() {
    if (events.isEmpty && blobs.isNotEmpty) return false;
    final lockedStreamPaths = <String>{};

    for (final lock in locks) {
      if (!lockedStreamPaths.add(lock.streamPath)) {
        return false;
      }
    }

    if (!events.every(
      (event) => lockedStreamPaths.contains(event.streamPath),
    )) {
      return false;
    }

    return true;
  }
}

class StreamLock {
  final String streamPath;

  /// The locked version. -1 means that the stream must not exist.
  final int originatingStreamVersion;

  const StreamLock({
    required this.streamPath,
    required this.originatingStreamVersion,
  });
}
