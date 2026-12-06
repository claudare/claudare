import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';

import '../dvv.dart';
import '../event.dart';
import '../event_id.dart';
import 'event_log.dart';

final _migrations = SqliteMigrations(migrationTable: 'migrations_ess')
  ..add(
    SqliteMigration(0, (tx) {
      tx.execute('''CREATE TABLE ess_events(
      position INTEGER PRIMARY KEY,
      actor TEXT NOT NULL,
      sequence INTEGER NOT NULL CHECK(sequence >= 1),
      dependency BLOB NOT NULL,
      payload BLOB NOT NULL
    )''');
      tx.execute('''CREATE UNIQUE INDEX idx_ess_events_actor_sequence
        ON ess_events(actor, sequence)''');
    }),
  );

/// Persists ESS events in an injected SQLite database.
class SqliteEventLog implements EventLog {
  final IsolateSqlite _database;

  SqliteEventLog(this._database);

  /// Creates or migrates the event log schema before use.
  Future<void> migrate() => _migrations.migrate(_database);

  /// Closes the supplied database after its consumers have stopped.
  Future<void> close() => _database.close();

  @override
  Future<void> save(StoredEvent event) => _database.transaction((tx) {
    final next = tx.queryValue<int>(
      'SELECT COALESCE(MAX(position), -1) + 1 FROM ess_events',
    );
    if (event.position != next) {
      throw Exception('Expected position $next, got ${event.position}');
    }
    tx.execute(
      '''INSERT INTO ess_events(position, actor, sequence, dependency, payload)
      VALUES (?, ?, ?, ?, ?)''',
      [
        event.position,
        event.id.actor.toString(),
        event.id.sequence,
        event.dep.toBytes(),
        event.bytes,
      ],
    );
  });

  @override
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize) async {
    RangeError.checkNotNegative(cursor + 1, 'cursor + 1');
    RangeError.checkNotNegative(pageSize, 'pageSize');
    return _database.transaction((tx) {
      final events = [
        for (final row in _page(tx, cursor, pageSize))
          StoredEvent(
            position: row.field<int>('position'),
            id: _eventId(row),
            dep: Dvv.fromBytes(row.field<Uint8List>('dependency')),
            bytes: row.field<Uint8List>('payload'),
          ),
      ];
      return ReadResult(events, events.isEmpty ? cursor : events.last.position);
    });
  }

  @override
  Future<List<ReplicatedEvent>> getReplicationEvents(
    Dvv fromDvv,
    int pageSize,
  ) async {
    RangeError.checkNotNegative(pageSize, 'pageSize');
    return _database.transaction((tx) {
      final conditions = <String>[];
      final arguments = <Object>[];
      for (final entry in fromDvv.value.entries) {
        conditions.add('(actor <> ? OR sequence > ?)');
        arguments.addAll([entry.key.toString(), entry.value]);
      }
      final where = conditions.isEmpty
          ? ''
          : 'WHERE ${conditions.join(' AND ')}';
      final rows = tx.query(
        '''SELECT actor, sequence, dependency, payload FROM ess_events
           $where
           ORDER BY position LIMIT ?''',
        [...arguments, pageSize],
      );
      return [
        for (final row in rows)
          ReplicatedEvent(
            id: _eventId(row),
            dep: Dvv.fromBytes(row.field<Uint8List>('dependency')),
            bytes: row.field<Uint8List>('payload'),
          ),
      ];
    });
  }
}

Rows _page(SyncContext tx, int cursor, int size) => tx.query(
  '''SELECT position, actor, sequence, dependency, payload FROM ess_events
     WHERE position > ? ORDER BY position LIMIT ?''',
  [cursor, size],
);

EventId _eventId(Row row) => EventId(
  PublicKey.fromString(row.field<String>('actor')),
  row.field<int>('sequence'),
);
