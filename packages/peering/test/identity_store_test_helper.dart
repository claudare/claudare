import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:peering/peering.dart';

/// Creates SQLite identity stores for tests.
abstract final class ActorIdentityStoreTestHelper {
  /// Opens and migrates an in-memory store. The caller must close the store.
  static Future<SqliteActorIdentityStore> createMemoryStore() async {
    final database = IsolateSqlite();
    await database.openInMemory();
    try {
      final store = SqliteActorIdentityStore(database);
      await store.migrate();
      return store;
    } catch (_) {
      await database.close();
      rethrow;
    }
  }
}
