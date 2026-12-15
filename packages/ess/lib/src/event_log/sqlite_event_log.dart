import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';

import '../dvv.dart';
import '../event.dart';
import '../event_id.dart';
import 'event_log.dart';

/// Persists ESS events in an injected SQLite database.
class SqliteEventLog implements EventLog {
  final IsolateSqlite _database;
  final String _name;

  SqliteEventLog(this._database, {required this._name});

  String get _table => '${_name}_log';

  /// Creates or migrates the event log schema before use.
  Future<void> migrate() async {
    final migrations = SqliteMigrations(migrationTable: 'migrations_$_table')
      ..add(
        SqliteMigration(0, (tx) {
          tx.execute('''CREATE TABLE $_table(
      position INTEGER PRIMARY KEY AUTOINCREMENT,
      actor TEXT NOT NULL,
      sequence INTEGER NOT NULL CHECK(sequence >= 1),
      dependency BLOB NOT NULL,
      payload BLOB NOT NULL
    )''');
          tx.execute('''CREATE UNIQUE INDEX idx_${_table}_actor_sequence
        ON $_table(actor, sequence)''');
        }),
      );
    await migrations.migrate(_database);
  }

  /// Closes the supplied database after its consumers have stopped.
  Future<void> close() => _database.close();

  @override
  Future<int> save(ReplicatedEvent event) => _database.transaction((tx) {
    final result = tx.execute(
      '''INSERT INTO $_table(actor, sequence, dependency, payload)
         VALUES (?, ?, ?, ?)''',
      [
        event.id.actor.toString(),
        event.id.sequence,
        event.dep.toBytes(),
        event.bytes,
      ],
    );
    return result.rowId;
  });

  @override
  Future<void> reset() => _database.transaction((tx) {
    tx.execute('DELETE FROM $_table');
    tx.execute("DELETE FROM sqlite_sequence WHERE name = '$_table'");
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
        '''SELECT actor, sequence, dependency, payload FROM $_table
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

  Rows _page(SyncContext tx, int cursor, int size) => tx.query(
    '''SELECT position, actor, sequence, dependency, payload FROM $_table
     WHERE position > ? ORDER BY position LIMIT ?''',
    [cursor, size],
  );
}

EventId _eventId(Row row) => EventId(
  PublicKey.fromString(row.field<String>('actor')),
  row.field<int>('sequence'),
);
