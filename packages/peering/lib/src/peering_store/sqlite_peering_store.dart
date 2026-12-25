import 'dart:typed_data';

import 'package:isolate_sqlite/isolate_sqlite.dart';

import '../peering/peering.dart';
import 'peering_store.dart';

/// Persists one peering snapshot in an open SQLite database.
class SqlitePeeringStore implements PeeringStore {
  final IsolateSqlite _database;
  final _codec = PeeringStateBinaryCodec();

  new(this._database);

  /// Call before using the store to create the snapshot table if needed.
  Future<void> migrate() async {
    await _database.execute('''CREATE TABLE IF NOT EXISTS peering_state(
      id INTEGER PRIMARY KEY CHECK(id = 1),
      snapshot BLOB NOT NULL
    )''');
  }

  @override
  Future<void> set(PeeringState value) async {
    await _database.execute(
      'INSERT OR REPLACE INTO peering_state VALUES (1, ?)',
      [_codec.toBinary(value)],
    );
  }

  @override
  Future<PeeringState?> get() async {
    final row = await _database.queryRow('SELECT snapshot FROM peering_state');
    if (row == null) return null;
    return _codec.fromBinary(row.field<Uint8List>('snapshot'));
  }

  @override
  Future<void> clear() async {
    await _database.execute('DELETE FROM peering_state');
  }
}
