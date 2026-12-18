import 'dart:async';

import 'package:cqrs/src/cqrs/blob_metadata.dart';

import 'package:cqrs/src/cqrs/command/stored_command.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';
import 'package:cqrs/src/cqrs/command/command_changes.dart';
import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:cqrs/src/cqrs/event/encoded_event.dart';
import 'package:cqrs/src/cqrs/event/event_append.dart';
import 'package:cqrs/src/cqrs/event/event_id.dart';
import 'package:cqrs/src/cqrs/event/stored_event.dart';
import 'package:cqrs/src/cqrs/event_store/event_store.dart';
import 'package:cqrs/src/cqrs/exception/concurrency_problem.dart';
import 'package:cqrs/src/cqrs/exception/event_store_exception.dart';
import 'package:cqrs/src/cqrs/exception/out_of_order_exception.dart';
import 'package:cqrs/src/cqrs/exception/stream_deleted_exception.dart';
import 'package:cqrs/src/cqrs/log_filter.dart';
import 'package:mutex/mutex.dart';

/// [MemoryEventStore] is an in-memory implementation of [EventStore].
///
/// This is a reference implementation of the [EventStore].
/// It is slow yet correct.
class MemoryEventStore implements EventStore {
  final _commandChanges = StreamController<CommandChange>.broadcast();
  final _streamChanges = StreamController<StreamChange>.broadcast();
  final _blobChanges = StreamController<BlobChange>.broadcast();

  final List<_MemoryLogCommand> _commands = [];
  final List<_MemoryLogEvent> _events = [];
  // Each stream links to zero-based indexes in _events, in stream order.
  final Map<String, List<int>> _streamVersions = {};
  final Map<String, bool> _streamDeleted = {};
  var _blobs =
      <String, ({int position, CommandId owner, BlobMetadata metadata})>{};
  int _nextBlobPosition = 0;

  final int _eventFetchPageSize;
  final ReadWriteMutex _mutex = ReadWriteMutex();

  MemoryEventStore({int eventFetchPageSize = 10})
    : _eventFetchPageSize = eventFetchPageSize {
    if (eventFetchPageSize <= 0) {
      throw ArgumentError.value(eventFetchPageSize, 'eventFetchPageSize');
    }
  }

  @override
  Stream<CommandChange> get commandChanges => _commandChanges.stream;

  @override
  Stream<StreamChange> get streamChanges => _streamChanges.stream;

  @override
  Stream<BlobChange> get blobChanges => _blobChanges.stream;

  void _publishChanges(
    ChangeOrigin origin,
    CommandId commandId,
    List<EventAppend> events,
  ) {
    _commandChanges.add(CommandChange(origin: origin, commandId: commandId));
    final streams = {for (final event in events) event.streamPath};
    for (final stream in streams) {
      _streamChanges.add(StreamChange(stream: stream));
    }
  }

  Future<T> _read<T>(String message, T Function() action) =>
      _mutex.protectRead(() async => _guard(message, action));

  Future<T> _write<T>(String message, T Function() action) =>
      _mutex.protectWrite(() async => _guard(message, action));

  T _guard<T>(String message, T Function() action) {
    try {
      return action();
    } on ConcurrencyProblem {
      rethrow;
    } on StreamDeletedException {
      rethrow;
    } on OutOfOrderException {
      rethrow;
    } on Exception catch (cause, stackTrace) {
      Error.throwWithStackTrace(
        EventStoreException(message, cause: cause),
        stackTrace,
      );
    }
  }

  (String, int) _streamPosition(int eventIndex) {
    for (final entry in _streamVersions.entries) {
      final position = entry.value.indexOf(eventIndex);
      if (position >= 0) return (entry.key, position);
    }
    throw StateError('log event has no stream link');
  }

  CommandDependency _logVersion() {
    final values = <String, int>{};
    for (final command in _commands) {
      final id = command.commandId;
      final current = values[id.actor] ?? 0;
      if (id.sequence > current) values[id.actor] = id.sequence;
    }
    return CommandDependency(values);
  }

  @override
  Future<PaginatedResult<BlobMetadata>> getNextBlobMetadatas(
    int logPosition,
    int count,
  ) => _read('Failed to read blobs', () {
    if (logPosition < 0) throw ArgumentError.value(logPosition, 'logPosition');
    if (count <= 0) throw ArgumentError.value(count, 'count');
    final entries = _blobs.values
        .where((entry) => entry.position >= logPosition)
        .take(count)
        .toList();
    return PaginatedResult(
      data: [for (final entry in entries) entry.metadata],
      next: entries.isEmpty ? null : entries.last.position + 1,
    );
  });

  @override
  Future<EventDatabaseState> getState() =>
      _read('Failed to get state', _getState);

  @override
  Future<List<CommandId>> getNextCommandIds(
    CommandDependency dependency,
    int count,
  ) => _read('Failed to get next command IDs', () {
    if (count <= 0) {
      throw ArgumentError.value(count, 'count', 'must be positive');
    }
    final ids = <CommandId>[];
    for (final command in _commands) {
      final id = command.commandId;
      if (id.sequence <= dependency.value(id.actor)) continue;
      ids.add(id);
      if (ids.length == count) break;
    }
    return ids;
  });

  EventDatabaseState _getState() => EventDatabaseState(
    lastCommandLogPosition: _commands.isEmpty ? -1 : _commands.last.logPosition,
    lastEventLogPosition: _events.isEmpty ? -1 : _events.last.logPosition,
    logVersion: _logVersion(),
  );

  @override
  Future<int> getLogPosition(LogFilter filter) =>
      _read('Failed to get log position', () {
        for (var index = _events.length - 1; index >= 0; index--) {
          final (streamPath, _) = _streamPosition(index);
          if (filter.doesMatchPath(streamPath)) {
            return _events[index].logPosition;
          }
        }
        return -1;
      });

  @override
  Future<StreamInfo> getStreamInfo(String streamPath) =>
      _read("Failed to get stream info for '$streamPath'", () {
        final indexes = _streamVersions[streamPath];
        if (indexes == null || indexes.isEmpty) {
          return const StreamInfo.streamDoesNotExist();
        }
        return StreamInfo(
          version: indexes.length - 1,
          isDeleted: _streamDeleted[streamPath] ?? false,
        );
      });

  int? _getStreamVersion(String streamPath) {
    final indexes = _streamVersions[streamPath];
    return indexes == null || indexes.isEmpty ? null : indexes.length - 1;
  }

  @override
  Future<PaginatedResult<StoredEvent>> getStreamEvents(
    String streamPath,
    int fromVersion,
  ) => _read('Failed to get stream events', () {
    if (fromVersion < 0) {
      throw ArgumentError('fromVersion must be non-negative');
    }
    final indexes = _streamVersions[streamPath] ?? const <int>[];
    final events = <StoredEvent>[];
    for (
      var version = fromVersion;
      version < indexes.length && events.length < _eventFetchPageSize;
      version++
    ) {
      final event = _events[indexes[version]];
      events.add(
        StoredEvent(
          streamPath: streamPath,
          eventId: event.eventId,
          encodedEvent: event.encodedEvent,
          occuredAt: event.occuredAt,
          position: event.logPosition,
          version: version,
        ),
      );
    }
    return PaginatedResult(
      data: events,
      next: events.isEmpty ? null : events.last.version + 1,
    );
  });

  @override
  Future<PaginatedResult<StoredEvent>> getLogEvents(
    LogFilter filter,
    int fromPosition,
  ) => _read('Failed to get log events', () {
    if (fromPosition < 0) {
      throw ArgumentError('fromPosition must be non-negative');
    }
    final events = <StoredEvent>[];
    for (
      var index = 0;
      index < _events.length && events.length < _eventFetchPageSize;
      index++
    ) {
      final event = _events[index];
      if (event.logPosition < fromPosition) continue;
      final (streamPath, version) = _streamPosition(index);
      if (!filter.doesMatchPath(streamPath)) continue;
      events.add(
        StoredEvent(
          eventId: event.eventId,
          streamPath: streamPath,
          encodedEvent: event.encodedEvent,
          occuredAt: event.occuredAt,
          position: event.logPosition,
          version: version,
        ),
      );
    }
    return PaginatedResult(
      data: events,
      next: events.isEmpty ? null : events.last.position + 1,
    );
  });

  @override
  Future<StoredCommand?> getStoredCommand(CommandId commandId) =>
      _read('Failed to get stored command $commandId', () {
        for (final command in _commands) {
          if (command.commandId == commandId) {
            return StoredCommand(
              commandId: commandId,
              dependency: command.dependency,
              occuredAt: command.occuredAt,
              blobs: [
                for (final entry in _blobs.values)
                  if (entry.owner == commandId) entry.metadata,
              ],
              events: [
                for (var index = 0; index < _events.length; index++)
                  if (_events[index].eventId.commandId == commandId)
                    StoredCommandEvent(
                      streamPath: _streamPosition(index).$1,
                      encodedEvent: _events[index].encodedEvent,
                      occuredAt: _events[index].occuredAt,
                    ),
              ],
            );
          }
        }
        return null;
      });

  void _append({
    required CommandId commandId,
    required CommandDependency dependency,
    required DateTime occuredAt,
    required List<EventAppend> events,
    required List<BlobMetadata> blobs,
    required bool remote,
  }) {
    final updated = blobs.isEmpty ? _blobs : Map.of(_blobs);
    var position = _nextBlobPosition;
    for (final blob in blobs) {
      final previous = updated.remove(blob.blobId);
      if (blob is BlobDeleted && previous == null) {
        throw Exception('Unknown blob: ${blob.blobId}');
      }
      if (blob is BlobCreated && previous != null) {
        throw Exception('Duplicate blob: ${blob.blobId}');
      }
      updated[blob.blobId] = (
        position: position++,
        owner: previous?.owner ?? commandId,
        metadata: blob,
      );
    }
    final command = _MemoryLogCommand(
      commandId: commandId,
      dependency: dependency,
      occuredAt: occuredAt,
      logPosition: _commands.length,
    );
    final appended = <_MemoryLogEvent>[];
    final streamVersions = <String, List<int>>{};
    final deleted = Map<String, bool>.from(_streamDeleted);
    final streamsToErase = <String>{};
    final normalized = <EventAppend>[];
    for (final event in events) {
      final isMarker = event.encodedEvent.isStreamDeleted;
      final isApplication =
          !event.encodedEvent.isStreamDeleted &&
          !event.encodedEvent.isEventErased;
      if (isApplication && (deleted[event.streamPath] ?? false)) {
        if (!remote) throw StreamDeletedException(event.streamPath);
        normalized.add(
          EventAppend(
            streamPath: event.streamPath,
            encodedEvent: EncodedEvent.eventErased(),
            occuredAt: event.occuredAt,
          ),
        );
      } else {
        normalized.add(event);
      }
      if (isMarker) {
        deleted[event.streamPath] = true;
        streamsToErase.add(event.streamPath);
      }
    }
    for (final streamPath in streamsToErase) {
      for (final index in _streamVersions[streamPath] ?? const <int>[]) {
        final event = _events[index];
        if (!event.encodedEvent.isStreamDeleted &&
            !event.encodedEvent.isEventErased) {
          event.encodedEvent = EncodedEvent.eventErased();
        }
      }
    }
    final persisted = [
      for (final event in normalized)
        if (streamsToErase.contains(event.streamPath) &&
            !event.encodedEvent.isStreamDeleted &&
            !event.encodedEvent.isEventErased)
          EventAppend(
            streamPath: event.streamPath,
            encodedEvent: EncodedEvent.eventErased(),
            occuredAt: event.occuredAt,
          )
        else
          event,
    ];
    for (final (index, event) in persisted.indexed) {
      final eventIndex = _events.length + index;
      appended.add(
        _MemoryLogEvent(
          eventId: EventId(commandId.actor, commandId.sequence, index),
          encodedEvent: event.encodedEvent,
          occuredAt: event.occuredAt,
          logPosition: eventIndex,
        ),
      );
      streamVersions
          .putIfAbsent(
            event.streamPath,
            () => [...?_streamVersions[event.streamPath]],
          )
          .add(eventIndex);
    }
    _blobs = updated;
    _nextBlobPosition = position;
    _commands.add(command);
    _events.addAll(appended);
    _streamVersions.addAll(streamVersions);
    _streamDeleted.addAll(deleted);
  }

  @override
  Future<void> addStoredCommand(StoredCommand command) =>
      _write('Failed to add stored command', () {
        final frontier = _logVersion();
        final id = command.commandId;
        final sequence = frontier.value(id.actor);
        if (id.sequence > 0 && id.sequence <= sequence) return;
        if (command.events.isEmpty) {
          throw ArgumentError('stored command must contain events');
        }
        if (!frontier.contains(command.dependency) ||
            id.sequence != sequence + 1) {
          throw OutOfOrderException(id);
        }
        final events = [
          for (final event in command.events)
            EventAppend(
              streamPath: event.streamPath,
              encodedEvent: event.encodedEvent,
              occuredAt: event.occuredAt,
            ),
        ];
        _append(
          commandId: command.commandId,
          dependency: command.dependency,
          occuredAt: command.occuredAt,
          events: events,
          blobs: command.blobs,
          remote: true,
        );
        if (command.blobs.isNotEmpty) {
          _blobChanges.add(const BlobChange(origin: ChangeOrigin.remote));
        }
        _publishChanges(ChangeOrigin.remote, command.commandId, events);
      });

  @override
  Future<void> saveChanges(CommandChanges changes) =>
      _write('Failed to append command batch', () {
        if (changes.events.isEmpty && changes.blobs.isNotEmpty) {
          throw ArgumentError('Blob changes require an event');
        }
        if (changes.isEmpty()) return;
        final state = _getState();
        if (!state.logVersion.contains(changes.dependency)) {
          throw StateError('command dependency is not in the log');
        }
        for (final lock in changes.locks) {
          if (_streamDeleted[lock.streamPath] ?? false) {
            throw StreamDeletedException(lock.streamPath);
          }
          final current = _getStreamVersion(lock.streamPath) ?? -1;
          if (current != lock.originatingStreamVersion) {
            throw ConcurrencyProblem();
          }
        }

        final sequence = state.logVersion.value(changes.actor) + 1;
        final commandId = CommandId(changes.actor, sequence);
        _append(
          commandId: commandId,
          dependency: changes.dependency,
          occuredAt: changes.occuredAt,
          events: changes.events,
          blobs: changes.blobs,
          remote: false,
        );
        if (changes.blobs.isNotEmpty) {
          _blobChanges.add(const BlobChange(origin: ChangeOrigin.local));
        }
        _publishChanges(ChangeOrigin.local, commandId, changes.events);
      });
}

class _MemoryLogCommand {
  final CommandId commandId;
  final CommandDependency dependency;
  final DateTime occuredAt;
  final int logPosition;

  _MemoryLogCommand({
    required this.commandId,
    required this.dependency,
    required this.occuredAt,
    required this.logPosition,
  });
}

class _MemoryLogEvent {
  final EventId eventId;
  EncodedEvent encodedEvent;
  final DateTime occuredAt;
  final int logPosition;

  _MemoryLogEvent({
    required this.eventId,
    required this.encodedEvent,
    required this.occuredAt,
    required this.logPosition,
  });
}
