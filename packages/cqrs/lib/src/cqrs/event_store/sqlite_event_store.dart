import 'dart:async';

import 'package:cqrs/src/cqrs/blob_metadata.dart';

import 'dart:typed_data';

import 'package:cqrs/src/cqrs/command/stored_command.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';
import 'package:cqrs/src/cqrs/command/command_changes.dart';
import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:cqrs/src/cqrs/event/encoded_event.dart';
import 'package:cqrs/src/cqrs/event/event_append.dart';
import 'package:cqrs/src/cqrs/event/event_id.dart';
import 'package:cqrs/src/cqrs/event/stored_event.dart';
import 'package:cqrs/src/cqrs/event/system_event_kinds.dart';
import 'package:cqrs/src/cqrs/event_store/event_store.dart';
import 'package:cqrs/src/cqrs/exception/concurrency_problem.dart';
import 'package:cqrs/src/cqrs/exception/event_store_exception.dart';
import 'package:cqrs/src/cqrs/exception/out_of_order_exception.dart';
import 'package:cqrs/src/cqrs/exception/stream_deleted_exception.dart';
import 'package:cqrs/src/cqrs/log_filter.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:pro_binary/pro_binary.dart';

final eventDatabaseMigrations =
    SqliteMigrations(migrationTable: 'migrations_event_database')..add(
      SqliteMigration(0, (tx) {
        tx.execute('''CREATE TABLE command(
          log_position INTEGER PRIMARY KEY NOT NULL CHECK(log_position >= 0),
          id_actor TEXT NOT NULL,
          id_sequence INTEGER NOT NULL,
          dependency BLOB NOT NULL,
          occured_at INTEGER NOT NULL,
          event_count INTEGER NOT NULL CHECK(event_count > 0),
          UNIQUE(id_actor, id_sequence)
        );''');
        tx.execute(
          'CREATE INDEX idx_command_id ON command(id_actor, id_sequence);',
        );
        tx.execute('''CREATE TABLE stream(
          stream_path TEXT PRIMARY KEY NOT NULL,
          version INTEGER NOT NULL,
          deleted INTEGER NOT NULL DEFAULT 0 CHECK(deleted IN (0, 1))
        );''');
        tx.execute('''CREATE TABLE event(
          log_position INTEGER PRIMARY KEY NOT NULL CHECK(log_position >= 0),
          id_actor TEXT NOT NULL,
          id_sequence INTEGER NOT NULL,
          id_index INTEGER NOT NULL CHECK(id_index >= 0),
          stream_path TEXT NOT NULL,
          stream_version INTEGER NOT NULL CHECK(stream_version >= 0),
          kind TEXT NOT NULL,
          detail BLOB NOT NULL,
          occured_at INTEGER NOT NULL,
          UNIQUE(id_actor, id_sequence, id_index)
        );''');
        // NOTE: event indexes are wierd.
        tx.execute(
          'CREATE INDEX idx_event_stream ON event(stream_path, stream_version);',
        );
        tx.execute('''CREATE UNIQUE INDEX idx_log_event_stream_version
          ON event(stream_path, stream_version);''');
        tx.execute('''CREATE TABLE blob(
          log_position INTEGER PRIMARY KEY NOT NULL CHECK(log_position >= 0),
          blob_id TEXT NOT NULL,
          id_actor TEXT NOT NULL,
          id_sequence INTEGER NOT NULL,
          deleted INTEGER NOT NULL CHECK(deleted IN (0, 1)),
          UNIQUE(blob_id)
        );''');
        tx.execute(
          'CREATE INDEX idx_blob_command ON blob(id_actor, id_sequence)',
        );
      }),
    );

/// Stores commands and events in SQLite transactions.
class SqliteEventStore implements EventStore {
  final _commandChanges = StreamController<CommandChange>.broadcast();
  final _streamChanges = StreamController<StreamChange>.broadcast();
  final _blobChanges = StreamController<BlobChange>.broadcast();
  final IsolateSqlite _database;

  final int _eventFetchPageSize;

  SqliteEventStore(IsolateSqlite database, {int eventFetchPageSize = 10})
    : _database = database,
      _eventFetchPageSize = eventFetchPageSize {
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
    Set<String> streams,
  ) {
    _commandChanges.add(CommandChange(origin: origin, commandId: commandId));
    for (final stream in streams) {
      _streamChanges.add(StreamChange(stream: stream));
    }
  }

  Future<T> _transaction<T>(
    String message,
    T Function(SyncContext) action,
  ) async {
    try {
      return await _database.transaction(action);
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

  Future<void> close() => _database.close();

  /// Creates or migrates the event schema before use.
  Future<void> migrate() => eventDatabaseMigrations.migrate(_database);

  @override
  Future<PaginatedResult<BlobMetadata>> getNextBlobMetadatas(
    int logPosition,
    int count,
  ) => _transaction('Failed to read blobs', (tx) {
    if (logPosition < 0) throw ArgumentError.value(logPosition, 'logPosition');
    if (count <= 0) throw ArgumentError.value(count, 'count');
    final rows = tx.query(
      'SELECT blob_id, deleted, log_position FROM blob WHERE log_position >= ? ORDER BY log_position LIMIT ?',
      [logPosition, count],
    );
    return PaginatedResult(
      data: [for (final row in rows) _blobMetadata(row)],
      next: rows.isEmpty ? null : rows.last.field<int>('log_position') + 1,
    );
  });

  @override
  Future<EventDatabaseState> getState() =>
      _transaction('Failed to get state', _getState);

  @override
  Future<List<CommandId>> getNextCommandIds(
    CommandDependency dependency,
    int count,
  ) => _transaction('Failed to get next command IDs', (tx) {
    if (count <= 0) {
      throw ArgumentError.value(count, 'count', 'must be positive');
    }
    final batchSize = count * 2;
    final ids = <CommandId>[];
    var position = -1;
    while (ids.length < count) {
      final rows = tx.query(
        '''SELECT log_position, id_actor, id_sequence
        FROM command
        WHERE log_position > ?
        ORDER BY log_position ASC
        LIMIT ?;''',
        [position, batchSize],
      );
      for (final row in rows) {
        position = row.field<int>('log_position');
        final id = CommandId(
          row.field<String>('id_actor'),
          row.field<int>('id_sequence'),
        );
        if (id.sequence <= dependency.value(id.actor)) continue;
        ids.add(id);
        if (ids.length == count) break;
      }
      if (rows.length < batchSize) break;
    }
    return ids;
  });

  @override
  Future<StreamInfo> getStreamInfo(String streamPath) => _transaction(
    "Failed to get stream info for '$streamPath'",
    (tx) => _getStreamInfo(tx, streamPath),
  );

  @override
  Future<int> getLogPosition(LogFilter filter) =>
      _transaction('Failed to get log position', (tx) {
        final condition = switch (filter.type) {
          LogFilterType.all => '',
          LogFilterType.exact => 'WHERE stream_path = ?',
          LogFilterType.startsWith => 'WHERE instr(stream_path, ?) = 1',
        };
        return tx.queryValue<int>(
          '''SELECT COALESCE(MAX(log_position), -1)
          FROM event
          $condition;''',
          [if (filter.type != LogFilterType.all) filter.pattern],
        );
      });

  @override
  Future<PaginatedResult<StoredEvent>> getStreamEvents(
    String streamPath,
    int fromVersion,
  ) {
    final pageSize = _eventFetchPageSize;
    return _transaction('Failed to get stream events', (tx) {
      if (fromVersion < 0) {
        throw ArgumentError('fromVersion must be non-negative');
      }
      final rows = tx.query(
        '''SELECT
        id_actor, id_sequence, id_index, kind, detail,
        occured_at, stream_version, log_position
      FROM event
      WHERE stream_path = ?
        AND stream_version >= ?
      ORDER BY stream_version ASC
      LIMIT ?;''',
        [streamPath, fromVersion, pageSize],
      );
      final events = [
        for (final row in rows)
          StoredEvent(
            streamPath: streamPath,
            eventId: EventId(
              row.field<String>('id_actor'),
              row.field<int>('id_sequence'),
              row.field<int>('id_index'),
            ),
            encodedEvent: EncodedEvent(
              kind: row.field<String>('kind'),
              bytes: row.field<Uint8List>('detail'),
            ),
            occuredAt: _date(row.field<int>('occured_at')),
            version: row.field<int>('stream_version'),
            position: row.field<int>('log_position'),
          ),
      ];
      return PaginatedResult(
        data: events,
        next: events.isEmpty ? null : events.last.version + 1,
      );
    });
  }

  @override
  Future<PaginatedResult<StoredEvent>> getLogEvents(
    LogFilter filter,
    int fromPosition,
  ) {
    final pageSize = _eventFetchPageSize;
    return _transaction('Failed to get log events', (tx) {
      if (fromPosition < 0) {
        throw ArgumentError('fromPosition must be non-negative');
      }
      final condition = switch (filter.type) {
        LogFilterType.all => '',
        LogFilterType.exact => 'AND stream_path = ?',
        LogFilterType.startsWith => 'AND instr(stream_path, ?) = 1',
      };
      final rows = tx.query(
        '''SELECT
        id_actor, id_sequence, id_index, stream_path, kind, detail,
        occured_at, stream_version, log_position
      FROM event
      WHERE log_position >= ?
        $condition
      ORDER BY log_position ASC
      LIMIT ?;''',
        [
          fromPosition,
          if (filter.type != LogFilterType.all) filter.pattern,
          pageSize,
        ],
      );
      final events = [
        for (final row in rows)
          StoredEvent(
            streamPath: row.field<String>('stream_path'),
            eventId: EventId(
              row.field<String>('id_actor'),
              row.field<int>('id_sequence'),
              row.field<int>('id_index'),
            ),
            encodedEvent: EncodedEvent(
              kind: row.field<String>('kind'),
              bytes: row.field<Uint8List>('detail'),
            ),
            occuredAt: _date(row.field<int>('occured_at')),
            version: row.field<int>('stream_version'),
            position: row.field<int>('log_position'),
          ),
      ];
      return PaginatedResult(
        data: events,
        next: events.isEmpty ? null : events.last.position + 1,
      );
    });
  }

  @override
  Future<StoredCommand?> getStoredCommand(CommandId commandId) =>
      _transaction('Failed to get stored command $commandId', (tx) {
        final commandRow = tx.queryRow(
          '''SELECT dependency, occured_at
          FROM command
          WHERE id_actor = ?
            AND id_sequence = ?;''',
          [commandId.actor, commandId.sequence],
        );
        if (commandRow == null) return null;

        final eventRows = tx.query(
          '''SELECT stream_path, kind, detail, occured_at
          FROM event
          WHERE id_actor = ?
            AND id_sequence = ?
          ORDER BY id_index ASC;''',
          [commandId.actor, commandId.sequence],
        );
        final blobRows = tx.query(
          'SELECT blob_id, deleted FROM blob WHERE id_actor = ? AND id_sequence = ? ORDER BY log_position',
          [commandId.actor, commandId.sequence],
        );

        return StoredCommand(
          commandId: commandId,
          dependency: _decodeDependency(
            commandRow.field<Uint8List>('dependency'),
          ),
          occuredAt: _date(commandRow.field<int>('occured_at')),
          events: [
            for (final row in eventRows)
              StoredCommandEvent(
                streamPath: row.field<String>('stream_path'),
                encodedEvent: EncodedEvent(
                  kind: row.field<String>('kind'),
                  bytes: row.field<Uint8List>('detail'),
                ),
                occuredAt: _date(row.field<int>('occured_at')),
              ),
          ],
          blobs: [for (final row in blobRows) _blobMetadata(row)],
        );
      });

  @override
  Future<void> saveChanges(CommandChanges changes) async {
    final commandId = await _transaction('Failed to append command batch', (
      tx,
    ) {
      if (changes.events.isEmpty && changes.blobs.isNotEmpty) {
        throw ArgumentError('Blob changes require an event');
      }
      if (changes.isEmpty()) return null;
      final state = _getState(tx);
      if (!state.logVersion.contains(changes.dependency)) {
        throw StateError('command dependency is not in the log');
      }

      for (final lock in changes.locks) {
        final current = _getStreamInfo(tx, lock.streamPath);
        if (current.isDeleted) {
          throw StreamDeletedException(lock.streamPath);
        }
        if (current.version != lock.originatingStreamVersion) {
          throw ConcurrencyProblem();
        }
      }

      final sequence = state.logVersion.value(changes.actor) + 1;
      final commandId = CommandId(changes.actor, sequence);
      _append(
        tx,
        commandId: commandId,
        dependency: changes.dependency,
        occuredAt: changes.occuredAt,
        events: changes.events,
        blobs: changes.blobs,
        remote: false,
      );
      return commandId;
    });
    if (commandId == null) return;
    if (changes.blobs.isNotEmpty) {
      _blobChanges.add(const BlobChange(origin: ChangeOrigin.local));
    }
    _publishChanges(ChangeOrigin.local, commandId, {
      for (final event in changes.events) event.streamPath,
    });
  }

  @override
  Future<void> addStoredCommand(StoredCommand command) async {
    final added = await _transaction('Failed to add stored command', (tx) {
      final frontier = _getState(tx).logVersion;
      final id = command.commandId;
      final sequence = frontier.value(id.actor);
      if (id.sequence > 0 && id.sequence <= sequence) return false;
      if (command.events.isEmpty) {
        throw ArgumentError('stored command must contain events');
      }
      if (!frontier.contains(command.dependency) ||
          id.sequence != sequence + 1) {
        throw OutOfOrderException(id);
      }
      _append(
        tx,
        commandId: command.commandId,
        dependency: command.dependency,
        occuredAt: command.occuredAt,
        events: [
          for (final event in command.events)
            EventAppend(
              streamPath: event.streamPath,
              encodedEvent: event.encodedEvent,
              occuredAt: event.occuredAt,
            ),
        ],
        blobs: command.blobs,
        remote: true,
      );
      return true;
    });
    if (added) {
      if (command.blobs.isNotEmpty) {
        _blobChanges.add(const BlobChange(origin: ChangeOrigin.remote));
      }
      _publishChanges(ChangeOrigin.remote, command.commandId, {
        for (final event in command.events) event.streamPath,
      });
    }
  }
}

EventDatabaseState _getState(SyncContext tx) {
  final counters = tx.queryRow(
    '''SELECT
      (SELECT COALESCE(MAX(log_position), -1) FROM command) AS command_position,
      (SELECT COALESCE(MAX(log_position), -1) FROM event) AS event_position''',
  )!;
  final vectors = tx.query('''SELECT id_actor, MAX(id_sequence) AS id_sequence
      FROM command
      GROUP BY id_actor
      ORDER BY id_actor;''');
  return EventDatabaseState(
    lastCommandLogPosition: counters.field<int>('command_position'),
    lastEventLogPosition: counters.field<int>('event_position'),
    logVersion: CommandDependency({
      for (final row in vectors)
        row.field<String>('id_actor'): row.field<int>('id_sequence'),
    }),
  );
}

void _append(
  SyncContext tx, {
  required CommandId commandId,
  required CommandDependency dependency,
  required DateTime occuredAt,
  required List<EventAppend> events,
  required List<BlobMetadata> blobs,
  required bool remote,
}) {
  tx.execute(
    '''INSERT INTO command(log_position, id_actor, id_sequence,
      dependency, occured_at, event_count)
      VALUES (?, ?, ?, ?, ?, ?);''',
    [
      _nextLogPosition(tx, 'command'),
      commandId.actor,
      commandId.sequence,
      _encodeDependency(dependency),
      occuredAt.millisecondsSinceEpoch,
      events.length,
    ],
  );
  _insertLogEvents(tx, commandId, events);
  if (blobs.isEmpty) return;
  var position = _nextLogPosition(tx, 'blob');
  for (final blob in blobs) {
    if (blob is BlobCreated) {
      tx.execute(
        'INSERT INTO blob(log_position, blob_id, id_actor, id_sequence, deleted) VALUES (?, ?, ?, ?, 0)',
        [position++, blob.blobId, commandId.actor, commandId.sequence],
      );
    } else {
      final result = tx.execute(
        'UPDATE blob SET log_position = ?, deleted = 1 WHERE blob_id = ?',
        [position++, blob.blobId],
      );
      if (result.modified == 0) {
        throw Exception('Unknown blob: ${blob.blobId}');
      }
    }
  }
}

BlobMetadata _blobMetadata(Row row) => row.field<int>('deleted') == 1
    ? BlobDeleted(blobId: row.field<String>('blob_id'))
    : BlobCreated(blobId: row.field<String>('blob_id'));

int _nextLogPosition(SyncContext tx, String table) {
  final highest = tx
      .queryRow('SELECT MAX(log_position) AS position FROM $table')!
      .field<int?>('position');
  return highest == null ? 0 : highest + 1;
}

StreamInfo _getStreamInfo(SyncContext tx, String streamPath) {
  final row = tx.queryRow(
    'SELECT version, deleted FROM stream WHERE stream_path = ?;',
    [streamPath],
  );
  if (row == null) return StreamInfo.streamDoesNotExist();
  return StreamInfo(
    version: row.field<int>('version'),
    isDeleted: row.field<int>('deleted') != 0,
  );
}

/// Inserts events into a log. No concurrency checking!
void _insertLogEvents(
  SyncContext tx,
  CommandId commandId,
  List<EventAppend> events,
) {
  var logPosition = _nextLogPosition(tx, 'event');

  final streamNames = Set<String>.from(events.map((e) => e.streamPath));

  final Map<String, StreamInfo> streamInfos = {};
  for (final streamName in streamNames) {
    streamInfos[streamName] = _getStreamInfo(tx, streamName);
  }

  final Map<String, List<StreamAppend>> appends = {};
  final deletedStreams = {
    for (final entry in streamInfos.entries)
      if (entry.value.isDeleted) entry.key,
  };

  for (final (index, event) in events.indexed) {
    if (!appends.containsKey(event.streamPath)) {
      appends[event.streamPath] = [];
    }
    final encoded =
        deletedStreams.contains(event.streamPath) &&
            !event.encodedEvent.isStreamDeleted &&
            !event.encodedEvent.isEventErased
        ? EncodedEvent.eventErased()
        : event.encodedEvent;
    appends[event.streamPath]!.add(
      StreamAppend(
        logPosition: logPosition++,
        eventId: EventId(commandId.actor, commandId.sequence, index),
        encoded: encoded,
        occuredAt: event.occuredAt,
      ),
    );
    if (event.encodedEvent.isStreamDeleted) {
      deletedStreams.add(event.streamPath);
    }
  }

  // insert all events
  for (var MapEntry(key: streamPath, value: appends) in appends.entries) {
    _appendEventsToStream(
      tx,
      streamPath,
      streamInfos[streamPath]!.version,
      appends,
    );
  }

  for (var MapEntry(key: streamPath, value: appends) in appends.entries) {
    if (appends.any((append) => append.encoded.isStreamDeleted)) {
      _eraseStream(tx, streamPath);
    }
  }
}

class StreamAppend {
  final int logPosition;
  final EventId eventId;
  final EncodedEvent encoded;
  final DateTime occuredAt;

  const StreamAppend({
    required this.logPosition,
    required this.eventId,
    required this.encoded,
    required this.occuredAt,
  });
}

void _appendEventsToStream(
  SyncContext tx,
  String streamPath,
  int streamVersion,
  List<StreamAppend> appends,
) {
  for (final (index, append) in appends.indexed) {
    tx.execute(
      '''INSERT INTO event(log_position, id_actor, id_sequence, id_index,
        stream_path, stream_version, kind, detail, occured_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);''',
      [
        append.logPosition,
        append.eventId.actor,
        append.eventId.sequence,
        append.eventId.index,
        streamPath,
        streamVersion + index + 1,
        append.encoded.kind,
        append.encoded.bytes,
        append.occuredAt.millisecondsSinceEpoch,
      ],
    );
  }
  tx.execute(
    '''INSERT INTO stream(stream_path, version)
      VALUES (?, ?)
      ON CONFLICT(stream_path)
        DO UPDATE SET version = excluded.version;''',
    [streamPath, streamVersion + appends.length],
  );
}

void _eraseStream(SyncContext tx, String streamPath) {
  tx.execute(
    '''UPDATE event SET kind = ?, detail = ?
      WHERE stream_path = ? AND kind NOT IN (?, ?);''',
    [
      SystemEventKinds.eventErased,
      Uint8List(0),
      streamPath,
      SystemEventKinds.eventErased,
      SystemEventKinds.streamDeleted,
    ],
  );
  tx.execute(
    '''
    UPDATE stream
    SET
      deleted = 1
    WHERE
      stream_path = ?;
  ''',
    [streamPath],
  );
}

DateTime _date(int value) =>
    DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);

Uint8List _encodeDependency(CommandDependency vector) {
  final w = BinaryWriter();
  vector.encode(w);
  return w.takeBytes();
}

CommandDependency _decodeDependency(Uint8List value) {
  final r = BinaryReader(value);
  return CommandDependency.decode(r);
}
