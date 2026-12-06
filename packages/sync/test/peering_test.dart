import 'dart:convert';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:sync/src/peering/events.dart';
import 'package:sync/src/peering/peering.dart';
import 'package:sync/src/peering/state.dart';
import 'package:test/test.dart';

void main() {
  final first = PublicKey.staticValue(1);
  final second = PublicKey.staticValue(2);
  final key = PublicKey.staticValue(3);
  final codec = PeeringEventCodec();
  PeerData peer(String name) => PeerData(actor: key, name: name);
  late MemoryEventLog log;
  late Peering a;
  late Peering b;

  setUp(() {
    log = MemoryEventLog();
    a = Peering(eventLog: log, actor: first);
    b = Peering(eventLog: MemoryEventLog(), actor: second);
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

  for (final event in [
    PeerSelfRegistered(actor: key, name: 'alice'),
    PeerRenamed(actor: key, newName: 'bob'),
    PeerRemoved(actor: key),
    PeerAccepted(actor: key),
  ]) {
    test('${event.runtimeType} survives a codec round trip', () {
      final decoded = codec.decode(codec.encode(event));
      expect(decoded.actor, key);
      switch (event) {
        case PeerSelfRegistered(:final name):
          expect((decoded as PeerSelfRegistered).name, name);
        case PeerRenamed(:final newName):
          expect((decoded as PeerRenamed).newName, newName);
        case PeerRemoved():
          expect(decoded, isA<PeerRemoved>());
        case PeerAccepted():
          expect(decoded, isA<PeerAccepted>());
      }
    });
  }

  for (final type in ['unknown', PeerSelfRegistered.type, PeerRenamed.type]) {
    test('rejects invalid $type payload', () {
      final bytes = utf8.encode(
        jsonEncode({'actor': key.toString(), 'type': type}),
      );
      expect(() => codec.decode(bytes), throwsFormatException);
    });
  }

  test('replicated creation includes the initial name', () async {
    await a.selfRegister(peer('phone'));
    final events = await a.replication().getEventsToReplicate(Dvv.zero());
    await b.replication().addReplicatedEvent(events.single);
    expect((await b.query).allPeers().single.name, 'phone');
  });

  test('a created peer becomes active after explicit acceptance', () async {
    await a.selfRegister(peer('phone'));
    expect((await a.query).activePeers(), isEmpty);
    await a.command(PeerAccepted(actor: key));
    expect((await a.query).activePeers(), [key]);
  });

  test('replicated acceptance activates an unknown peer', () async {
    await a.command(PeerAccepted(actor: key));
    await replicate(a, b);
    expect((await b.query).activePeers(), [key]);
  });

  test('reopening restores accepted peers', () async {
    await a.command(PeerAccepted(actor: key));
    final query = await Peering(eventLog: log, actor: first).query;
    expect(query.activePeers(), [key]);
  });

  test('reopening restores renamed and removed peers', () async {
    await a.selfRegister(peer('phone'));
    await a.renamePeer(key, 'tablet');
    await a.removePeer(key);
    final query = await Peering(eventLog: log, actor: first).query;
    expect(query.activePeers(), isEmpty);
    expect(query.allPeers().single.name, 'tablet');
    expect(query.allPeers().single.removed, isTrue);
  });

  test('a causally later creation updates the name', () async {
    await a.selfRegister(peer('phone'));
    await a.selfRegister(peer('other'));
    expect((await a.query).allPeers().single.name, 'other');
  });

  test('creating a removed peer preserves its removal', () async {
    await a.selfRegister(peer('phone'));
    await a.removePeer(key);
    await a.selfRegister(peer('other'));
    final stored = (await a.query).allPeers().single;
    expect(stored.name, 'other');
    expect(stored.removed, isTrue);
  });

  test('concurrent creations converge on the same name', () async {
    await a.selfRegister(peer('first'));
    await b.selfRegister(peer('second'));
    await replicate(b, a);
    await replicate(a, b);
    expect((await a.query).allPeers().single.name, 'first');
    expect((await b.query).allPeers().single.name, 'first');
  });

  test('concurrent renames converge on the same name', () async {
    await a.selfRegister(peer('phone'));
    await replicate(a, b);
    await a.renamePeer(key, 'first');
    await b.renamePeer(key, 'second');
    await replicate(a, b);
    await replicate(b, a);
    expect((await a.query).allPeers().single.name, 'first');
    expect((await b.query).allPeers().single.name, 'first');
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
    expect((await a.query).allPeers(), isEmpty);
  });
}
