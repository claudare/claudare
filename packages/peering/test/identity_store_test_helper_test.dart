import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';

import 'identity_store_test_helper.dart';

void main() {
  test('memory helper returns a migrated store', () async {
    final store = await ActorIdentityStoreTestHelper.createMemoryStore();
    addTearDown(store.close);

    expect(await store.getLocal(), isNull);
    expect(await store.allPeers(), isEmpty);
  });

  test('memory helper creates independent databases', () async {
    final first = await ActorIdentityStoreTestHelper.createMemoryStore();
    addTearDown(first.close);
    final second = await ActorIdentityStoreTestHelper.createMemoryStore();
    addTearDown(second.close);
    await first.setLocal(
      LocalActorIdentity(publicKey: PublicKey.staticValue(1)),
    );

    expect(await second.getLocal(), isNull);
  });

  test('closing a helper store closes its database', () async {
    final store = await ActorIdentityStoreTestHelper.createMemoryStore();

    await store.close();

    await expectLater(store.getLocal(), throwsStateError);
  });
}
