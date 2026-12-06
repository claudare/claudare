import 'package:claudare_crypto/crypto.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';

void main() {
  test('the stored identity takes precedence over a later default', () async {
    final database = IsolateSqlite();
    await database.openInMemory();
    addTearDown(database.close);
    final first = StaticKeyPair(publicKey: PublicKey.staticValue(1));
    final store = SqliteIdentityStore(database, createIdentity: () => first);
    final initial = await store.getOrDefault();
    final stored = await SqliteIdentityStore(
      database,
      createIdentity: () => throw StateError('Expected an existing identity'),
    ).getOrDefault();

    expect(initial.publicKey, first.publicKey);
    expect(stored.publicKey, first.publicKey);
  });

  test('repeated reads use the cached identity', () async {
    final database = IsolateSqlite();
    await database.openInMemory();
    addTearDown(database.close);
    final store = SqliteIdentityStore(database);
    final identity = await store.getOrDefault();
    await database.close();

    expect(await store.getOrDefault(), same(identity));
  });
}
