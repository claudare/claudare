import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';

import 'identity_store.dart';

/// Stores a single identity in an open SQLite database.
class SqliteIdentityStore implements IdentityStore {
  final IsolateSqlite _database;
  final StaticKeyPair Function() _createIdentity;
  Future<StaticKeyPair>? _identity;

  new(this._database, {StaticKeyPair Function()? createIdentity})
    : _createIdentity = createIdentity ?? _createRandomIdentity;

  static StaticKeyPair _createRandomIdentity() =>
      StaticKeyPair(publicKey: PublicKey.secureRandom());

  @override
  Future<StaticKeyPair> getOrDefault() => _identity ??= _loadIdentity();

  Future<StaticKeyPair> _loadIdentity() async {
    try {
      final stored = await _database.transaction((tx) {
        tx.execute('''CREATE TABLE IF NOT EXISTS identity(
          id INTEGER PRIMARY KEY CHECK(id = 1),
          public_key BLOB NOT NULL
        );''');
        return _readIdentity(tx);
      });
      if (stored != null) return stored;

      final publicKeyBytes = _createIdentity().publicKey.bytes;
      return await _database.transaction((tx) {
        tx.execute(
          '''INSERT INTO identity(id, public_key) VALUES (1, ?)
          ON CONFLICT(id) DO NOTHING;''',
          [publicKeyBytes],
        );
        return _readIdentity(tx)!;
      });
    } catch (_) {
      _identity = null;
      rethrow;
    }
  }

  static StaticKeyPair? _readIdentity(SyncContext tx) {
    final row = tx.queryRow('SELECT public_key FROM identity WHERE id = 1;');
    if (row == null) return null;
    return StaticKeyPair(
      publicKey: PublicKey(row.field<Uint8List>('public_key')),
    );
  }
}
