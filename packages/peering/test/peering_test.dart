import 'dart:convert';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';

void main() {
  final first = PublicKey.staticValue(1);
  final second = PublicKey.staticValue(2);
  final key = PublicKey.staticValue(3);
  final codec = PeeringEventCodec();
  late _FailingProxyLog log;
  late Peering a;
  late Peering b;

  Future<Peering> openPeering(EventLog eventLog, PublicKey actor) async {
    final peering = Peering(eventLog: eventLog, actor: actor);
    await peering.init();
    return peering;
  }

  setUp(() async {
    log = _FailingProxyLog();
    a = await openPeering(log, first);
    b = await openPeering(MemoryEventLog(), second);
    await a.selfRegister('phone');
    await b.selfRegister('laptop');
  });

  Future<void> replicate(Peering from, Peering to) async {
    final receiver = to.replication();
    final events = await from.replication().getEventsToReplicate(
      receiver.currentDvv,
    );
    for (final event in events) {
      await receiver.addReplicatedEvent(event);
    }
  }

  test('applies the peer and proxy from a pairing message', () async {
    await b.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://proxy.example', group: 'home'),
    );
    await a.addPairingMessage((await b.query).pairingMessage());

    final snapshot = await (await openPeering(log, first)).query;
    expect(snapshot.activePeers(), [second]);
    expect(snapshot.getPeer(second)?.name, 'laptop');
    expect(snapshot.proxyConfig()?.url, 'wss://proxy.example');
    expect(snapshot.proxyConfig()?.group, 'home');
  });

  test('pairing without a relay preserves the configured proxy', () async {
    await a.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://proxy.example', group: 'home'),
    );
    await a.addPairingMessage((await b.query).pairingMessage());

    final snapshot = await a.query;
    expect(snapshot.activePeers(), [second]);
    expect(snapshot.proxyConfig()?.url, 'wss://proxy.example');
  });

  test('rejects pairing with the local device', () async {
    final message = (await a.query).pairingMessage();
    await expectLater(
      a.addPairingMessage(message),
      throwsA(PairingRejection.ownDevice),
    );
  });

  test('rejects pairing with a removed peer', () async {
    await a.acceptPeer(second);
    await a.removePeer(second);
    await expectLater(
      a.addPairingMessage((await b.query).pairingMessage()),
      throwsA(PairingRejection.removedDevice),
    );
  });

  test('retry writes only the proxy after a partial pairing save', () async {
    await b.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://proxy.example', group: 'home'),
    );
    final message = (await b.query).pairingMessage();
    log.failProxy = true;
    await expectLater(a.addPairingMessage(message), throwsException);
    expect((await a.query).getPeer(second)?.name, 'laptop');
    final beforeRetry = a.replication().currentDvv;

    log.failProxy = false;
    await a.addPairingMessage(message);
    expect((await a.query).proxyConfig()?.group, 'home');
    expect(
      await a.replication().getEventsToReplicate(beforeRetry),
      hasLength(1),
    );
  });

  test('disabling the proxy clears the saved configuration', () async {
    expect((await a.query).proxyConfig() != null, isFalse);
    await a.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://proxy.example', group: 'home'),
    );
    expect((await a.query).proxyConfig() != null, isTrue);
    await a.updateProxyTransport(null);
    final reopened = await openPeering(log, first);
    final config = (await reopened.query).proxyConfig();
    expect(config, isNull);
  });

  for (final event in [
    PeerSelfRegistered(actor: key, name: 'alice'),
    PeerRenamed(actor: key, newName: 'bob'),
    PeerRemoved(actor: key),
    PeerAccepted(actor: key),
    ProxyUpdated(
      config: ProxyTransportConfig(url: 'wss://proxy.example', group: 'home'),
    ),
    ProxyUpdated(config: null),
  ]) {
    test('${event.runtimeType} survives a codec round trip', () {
      final decoded = codec.decode(codec.encode(event));
      if (event is PeerMembershipEvent) {
        expect((decoded as PeerMembershipEvent).actor, key);
      }
      switch (event) {
        case PeerSelfRegistered(:final name):
          expect((decoded as PeerSelfRegistered).name, name);
        case PeerRenamed(:final newName):
          expect((decoded as PeerRenamed).newName, newName);
        case PeerRemoved():
          expect(decoded, isA<PeerRemoved>());
        case PeerAccepted():
          expect(decoded, isA<PeerAccepted>());
        case ProxyUpdated(:final config):
          final decodedConfig = (decoded as ProxyUpdated).config;
          expect(decodedConfig?.url, config?.url);
          expect(decodedConfig?.group, config?.group);
      }
    });
  }

  for (final (url, group) in [
    ('', 'notes'),
    ('ws://example.test', ''),
    ('ws://example.test', ' '),
    ('ws://example.test', 'notes-team'),
    ('ws://example.test', 'notes\n'),
    ('ws://example.test', 'é'),
    ('invalid', 'notes'),
    ('https://example.test', 'notes'),
    ('ws://', 'notes'),
  ]) {
    test('rejects invalid proxy configuration $url / $group', () {
      expect(
        () => ProxyTransportConfig(url: url, group: group),
        throwsFormatException,
      );
      if (url.isNotEmpty || group.isNotEmpty) {
        final bytes = utf8.encode(
          jsonEncode({'type': ProxyUpdated.type, 'url': url, 'group': group}),
        );
        expect(() => codec.decode(bytes), throwsFormatException);
      }
    });
  }

  test('concurrent proxy updates preserve a whole configuration', () async {
    await a.updateProxyTransport(
      ProxyTransportConfig(url: 'ws://first.test', group: 'aA09'),
    );
    await b.updateProxyTransport(
      ProxyTransportConfig(url: 'ws://second.test', group: 'second'),
    );
    await replicate(a, b);
    await replicate(b, a);
    final firstConfig = (await a.query).proxyConfig();
    final secondConfig = (await b.query).proxyConfig();
    expect((
      firstConfig!.url,
      firstConfig.group,
    ), anyOf(('ws://first.test', 'aA09'), ('ws://second.test', 'second')));
    expect(
      (secondConfig!.url, secondConfig.group),
      (firstConfig.url, firstConfig.group),
    );
  });

  test('replication rejects an invalid proxy event', () async {
    final event = ReplicatedEvent(
      id: EventId(second, 1),
      dep: Dvv.zero(),
      bytes: utf8.encode(
        jsonEncode({
          'type': ProxyUpdated.type,
          'url': 'ws://example.test',
          'group': '',
        }),
      ),
    );
    await expectLater(
      a.replication().addReplicatedEvent(event),
      throwsFormatException,
    );
    expect((await a.query).proxyConfig() != null, isFalse);
  });

  for (final type in ['unknown', PeerSelfRegistered.type, PeerRenamed.type]) {
    test('rejects invalid $type payload', () {
      final bytes = utf8.encode(
        jsonEncode({'actor': key.toString(), 'type': type}),
      );
      expect(() => codec.decode(bytes), throwsFormatException);
    });
  }

  test('replicated creation includes the initial name', () async {
    await replicate(a, b);
    final peer = (await b.query).otherPeers().single;
    expect(peer.name, 'phone');
    expect(peer.accepted, isFalse);
  });

  test('active peers exclude the local actor', () async {
    await a.acceptPeer(first);
    await a.acceptPeer(second);
    await replicate(b, a);
    expect((await a.query).activePeers(), [second]);
  });

  test('acceptPeer activates an unknown peer locally', () async {
    expect((await a.query).getPeer(key), isNull);
    await a.acceptPeer(key);
    expect((await a.query).activePeers(), [key]);
  });

  test('acceptPeer activates a registered peer locally', () async {
    await replicate(b, a);
    expect((await a.query).activePeers(), isEmpty);
    await a.acceptPeer(second);
    expect((await a.query).activePeers(), [second]);
  });

  test('acceptPeer requires local setup', () async {
    final peering = await openPeering(MemoryEventLog(), first);
    await expectLater(peering.acceptPeer(second), throwsStateError);
  });

  test('replicated acceptance activates an unknown peer', () async {
    await a.acceptPeer(key);
    await replicate(a, b);
    expect((await b.query).activePeers(), [key]);
  });

  test('reopening restores accepted peers', () async {
    await a.acceptPeer(second);
    final reopened = await openPeering(log, first);
    expect((await reopened.query).activePeers(), [second]);
  });

  test('reopening restores renamed and removed peers', () async {
    await replicate(b, a);
    await a.acceptPeer(second);
    await a.renamePeer(second, 'tablet');
    await a.removePeer(second);
    final reopened = await openPeering(log, first);
    final query = await reopened.query;
    expect(query.activePeers(), isEmpty);
    expect(query.otherPeers().single.name, 'tablet');
    expect(query.otherPeers().single.removed, isTrue);
  });

  test('a query retains the local name from when it was read', () async {
    final snapshot = await a.query;
    await a.selfRegister('other');
    expect(snapshot.ownPeer()?.name, 'phone');
    expect((await a.query).ownPeer()?.name, 'other');
  });

  test('creating a removed peer preserves its removal', () async {
    await replicate(b, a);
    await a.removePeer(second);
    await replicate(a, b);
    await b.selfRegister('other');
    await replicate(b, a);
    final stored = (await a.query).otherPeers().single;
    expect(stored.name, 'other');
    expect(stored.removed, isTrue);
  });

  test('concurrent registrations converge on both peers', () async {
    await replicate(b, a);
    await replicate(a, b);
    expect((await a.query).otherPeers().single.actor, second);
    expect((await b.query).otherPeers().single.actor, first);
  });

  test('concurrent renames converge on the same name', () async {
    await replicate(a, b);
    await replicate(b, a);
    await a.renamePeer(first, 'first');
    await b.renamePeer(first, 'second');
    await replicate(a, b);
    await replicate(b, a);
    expect((await a.query).ownPeer()?.name, 'first');
    expect((await b.query).otherPeers().single.name, 'first');
  });

  test('replicated removal of a missing peer is rejected', () async {
    final removal = ReplicatedEvent(
      id: EventId(second, 1),
      dep: Dvv.zero(),
      bytes: codec.encode(PeerRemoved(actor: key)),
    );
    await expectLater(
      a.replication().addReplicatedEvent(removal),
      throwsException,
    );
    expect((await a.query).otherPeers(), isEmpty);
  });
}

class _FailingProxyLog extends MemoryEventLog {
  bool failProxy = false;

  @override
  Future<int> save(ReplicatedEvent event) async {
    if (failProxy && PeeringEventCodec().decode(event.bytes) is ProxyUpdated) {
      throw Exception('Proxy write failed');
    }
    return super.save(event);
  }
}
