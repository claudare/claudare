import 'package:cqrs/src/cqrs/blob_metadata.dart';
import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:cqrs/src/cqrs/event/encoded_event.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';
import 'package:pro_binary/pro_binary.dart';

/// A command with its ordered events for replication.
class StoredCommand {
  final CommandId commandId;
  final CommandDependency dependency;
  final DateTime occuredAt;
  final List<StoredCommandEvent> events;
  final List<BlobMetadata> blobs;

  StoredCommand({
    required this.commandId,
    required this.dependency,
    required this.occuredAt,
    required List<StoredCommandEvent> events,
    required List<BlobMetadata> blobs,
  }) : blobs = List.unmodifiable(blobs),
       events = _validateEvents(List.unmodifiable(events));

  static List<StoredCommandEvent> _validateEvents(
    List<StoredCommandEvent> events,
  ) {
    final deletedStreams = {
      for (final event in events)
        if (event.encodedEvent.isStreamDeleted) event.streamPath,
    };
    for (final event in events) {
      if (deletedStreams.contains(event.streamPath) &&
          !event.encodedEvent.isStreamDeleted &&
          !event.encodedEvent.isEventErased) {
        throw StateError(
          'Deleted stream contains an application event for '
          '${event.streamPath}',
        );
      }
    }
    return events;
  }

  void encode(BinaryWriter w) {
    commandId.encode(w);
    dependency.encode(w);
    w.writeInt64(occuredAt.millisecondsSinceEpoch);
    w.writeVarUint(events.length);
    for (final event in events) {
      event.encode(w);
    }
    w.writeVarUint(blobs.length);
    for (final blob in blobs) {
      blob.encode(w);
    }
  }

  factory decode(BinaryReader r) => StoredCommand(
    commandId: CommandId.decode(r),
    dependency: CommandDependency.decode(r),
    occuredAt: DateTime.fromMillisecondsSinceEpoch(r.readInt64()),
    events: List.generate(r.readVarUint(), (_) => StoredCommandEvent.decode(r)),
    blobs: List.generate(r.readVarUint(), (_) => BlobMetadata.decode(r)),
  );

  @override
  String toString() =>
      'StoredCommand(commandId: $commandId, dependency: $dependency, '
      'occuredAt: $occuredAt, events: $events, blobs: $blobs)';
}

/// An event in a [StoredCommand], positioned by its list index.
class StoredCommandEvent {
  final String streamPath;
  final EncodedEvent encodedEvent;
  final DateTime occuredAt;

  const StoredCommandEvent({
    required this.streamPath,
    required this.encodedEvent,
    required this.occuredAt,
  });

  void encode(BinaryWriter w) {
    w.writeVarString(streamPath);
    w.writeVarString(encodedEvent.kind);
    w.writeVarBytes(encodedEvent.bytes);
    w.writeVarUint(occuredAt.millisecondsSinceEpoch);
  }

  factory decode(BinaryReader r) => StoredCommandEvent(
    streamPath: r.readVarString(),
    encodedEvent: EncodedEvent(
      kind: r.readVarString(),
      bytes: r.readVarBytes(),
    ),
    occuredAt: DateTime.fromMillisecondsSinceEpoch(r.readVarUint()),
  );

  @override
  String toString() =>
      'StoredCommandEvent(streamPath: $streamPath, '
      'kind: ${encodedEvent.kind}, '
      'occuredAt: $occuredAt)';
}
