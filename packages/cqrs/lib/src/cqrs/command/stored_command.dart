import 'dart:convert';

import 'package:cqrs/src/cqrs/blob_metadata.dart';
import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:cqrs/src/cqrs/event/encoded_event.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';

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

  Map<String, dynamic> toJson() => {
    'commandId': commandId.toJson(),
    'dependency': dependency.toJson(),
    'occuredAt': occuredAt.toUtc().toIso8601String(),
    'events': [for (final event in events) event.toJson()],
    'blobs': [for (final blob in blobs) blob.toJson()],
  };

  factory StoredCommand.fromJson(Map<String, dynamic> json) => StoredCommand(
    commandId: CommandId.fromJson(json['commandId'] as List<dynamic>),
    dependency: CommandDependency.fromJson(
      json['dependency'] as Map<String, dynamic>,
    ),
    occuredAt: DateTime.parse(json['occuredAt'] as String),
    events: [
      for (final event in json['events'] as List<dynamic>)
        StoredCommandEvent.fromJson(event as Map<String, dynamic>),
    ],
    blobs: [
      for (final blob in json['blobs'] as List<dynamic>)
        BlobMetadata.fromJson(blob as Map<String, dynamic>),
    ],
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

  Map<String, dynamic> toJson() => {
    'streamPath': streamPath,
    'kind': encodedEvent.kind,
    'bytes': base64Encode(encodedEvent.bytes),
    'occuredAt': occuredAt.toUtc().toIso8601String(),
  };

  factory StoredCommandEvent.fromJson(Map<String, dynamic> json) =>
      StoredCommandEvent(
        streamPath: json['streamPath'] as String,
        encodedEvent: EncodedEvent(
          kind: json['kind'] as String,
          bytes: base64Decode(json['bytes'] as String),
        ),
        occuredAt: DateTime.parse(json['occuredAt'] as String),
      );

  @override
  String toString() =>
      'StoredCommandEvent(streamPath: $streamPath, '
      'kind: ${encodedEvent.kind}, '
      'occuredAt: $occuredAt)';
}
