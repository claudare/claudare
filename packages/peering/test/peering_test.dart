import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  final codec = PeeringStateBinaryCodec();
  final a = PublicKey.staticValue(1);
  final b = PublicKey.staticValue(2);
  final first = ProxyTransportConfig(url: 'ws://first.test', group: '1');
  final second = ProxyTransportConfig(url: 'ws://second.test', group: '2');

  for (final backend in ['memory', 'sqlite']) {
    group(backend, () {
      late PeeringStore store;
      setUp(() async {
        if (backend == 'memory') {
          store = MemoryPeeringStore();
        } else {
          final db = IsolateSqlite();
          await db.openInMemory();
          addTearDown(db.close);
          final sqlite = SqlitePeeringStore(db);
          await sqlite.migrate();
          store = sqlite;
        }
      });

      test('initialization persists an unnamed local record', () async {
        await Peering.create(store, a);
        final other = await Peering.create(store, b);
        expect(other.activePeers.single.publicKey, a);
        expect(other.activePeers.single.name, isEmpty);
      });

      test('reopening restores local metadata and proxy settings', () async {
        final device = await Peering.create(store, a);
        await device.changeName('Phone');
        await device.updateProxyConfig(first);
        final reopened = await Peering.create(store, a);
        expect(reopened.name, 'Phone');
        expect(reopened.proxyConfig?.url, first.url);
      });

      test('a removed local identity stays removed on reopen', () async {
        final device = await Peering.create(store, a);
        final other = await _device(b);
        await other.removePeer(a);
        await device.mergeReplicationData(other.getReplicationData());
        final reopened = await Peering.create(store, a);
        expect(reopened.isRemoved, isTrue);
        expect(reopened.name, isEmpty);
        await expectLater(reopened.changeName('New'), throwsStateError);
      });

      test('clearing discards the snapshot', () async {
        await Peering.create(store, a);
        await store.clear();
        expect(await store.get(), isNull);
      });
    });
  }

  test('an older name cannot replace a newer name', () async {
    final device = await _device(a);
    final other = await _device(b);
    await other.changeName('Old');
    final stale = other.getReplicationData();
    await other.changeName('New');
    await device.mergeReplicationData(other.getReplicationData());
    await device.mergeReplicationData(stale);
    expect(device.activePeers.single.name, 'New');
  });

  // this is okay
  test(
    'an active peer can update a removed device through replication',
    () async {
      final store = MemoryPeeringStore();
      final device = await Peering.create(store, a);
      final other = await _device(b);
      await device.mergeReplicationData(other.getReplicationData());
      await other.removePeer(a);
      await device.mergeReplicationData(other.getReplicationData(), source: b);

      await other.changeName('Tablet');
      await device.mergeReplicationData(other.getReplicationData(), source: b);

      final reopened = await Peering.create(store, a);
      expect(reopened.isRemoved, isTrue);
      expect(reopened.activePeers.single.name, 'Tablet');
    },
  );

  test('a removed peer stays removed after a newer rename', () async {
    final device = await _device(a);
    final other = await _device(b);
    await device.mergeReplicationData(other.getReplicationData());
    await device.removePeer(b);
    await other.changeName('Later');
    await device.mergeReplicationData(other.getReplicationData());
    expect(device.activePeers, isEmpty);
    expect(device.getPeerStatus(b), PeerStatus.removed);
  });

  test('local removal cannot target the current device', () async {
    final device = await _device(a);
    await expectLater(device.removePeer(a), throwsArgumentError);
    expect(device.isRemoved, isFalse);
  });

  test('equal proxy versions converge on the higher writer key', () async {
    final left = await _device(a);
    final right = await _device(b);
    await left.updateProxyConfig(first);
    await right.updateProxyConfig(second);
    final before = left.getReplicationData();
    await left.mergeReplicationData(right.getReplicationData());
    await right.mergeReplicationData(before);
    expect(left.proxyConfig?.url, second.url);
    expect(right.proxyConfig?.url, second.url);
  });

  test(
    'disabling a proxy survives a snapshot round trip and stale merge',
    () async {
      final left = await _device(a);
      final right = await _device(b);
      await right.updateProxyConfig(first);
      final stale = right.getReplicationData();
      await left.mergeReplicationData(stale);
      await left.updateProxyConfig(null);
      await right.mergeReplicationData(
        codec.fromBinary(codec.toBinary(left.getReplicationData())),
      );
      await right.mergeReplicationData(stale);
      expect(right.proxyConfig, isNull);
    },
  );

  test('skipping initial setup leaves the incoming proxy enabled', () async {
    final left = await _device(a);
    final right = await _device(b);
    await left.updateProxyConfig(first);
    await right.updateProxyConfig(null);
    await right.mergeReplicationData(left.getReplicationData());
    expect(right.proxyConfig?.url, first.url);
  });

  test('truncated snapshots are rejected', () {
    expect(
      () => codec.fromBinary(Uint8List.fromList([0, 0])),
      throwsFormatException,
    );
  });

  test('overlapping writes preserve both updates', () async {
    final device = await _device(a);
    await Future.wait([
      device.changeName('Phone'),
      device.updateProxyConfig(first),
    ]);
    expect(device.name, 'Phone');
    expect(device.proxyConfig?.url, first.url);
  });

  test('failed persistence publishes no change', () async {
    final store = _FailingStore();
    final peering = await Peering.create(store, a);
    final changes = <PublicKey>[];
    final subscription = peering.changes.listen(changes.add);
    addTearDown(subscription.cancel);
    store.fail = true;
    await expectLater(peering.changeName('Unsaved'), throwsException);
    expect(changes, isEmpty);
  });

  test('failed persistence leaves the previous snapshot available to the next write', () async {
    final store = _FailingStore();
    final device = await Peering.create(store, a);
    store.fail = true;
    final failed = device.changeName('Unsaved');
    final next = device.updateProxyConfig(first);
    await expectLater(failed, throwsException);
    await next;
    expect(device.name, isEmpty);
    expect(device.proxyConfig?.url, first.url);
  });

  test('repeated merges skip persistence', () async {
    final store = _FailingStore();
    final device = await Peering.create(store, a);
    final other = await _device(b);
    await device.mergeReplicationData(other.getReplicationData());
    store.fail = true;
    await device.mergeReplicationData(other.getReplicationData());
    expect(store.fail, isTrue);
  });
}

Future<Peering> _device(PublicKey key) =>
    Peering.create(MemoryPeeringStore(), key);

class _FailingStore extends MemoryPeeringStore {
  bool fail = false;

  @override
  Future<void> set(PeeringState value) async {
    if (fail) {
      fail = false;
      throw Exception('Write failed');
    }
    await super.set(value);
  }
}
