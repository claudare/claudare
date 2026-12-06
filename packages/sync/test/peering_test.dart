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
    PeerAdded(actor: key, name: 'alice'),
    PeerRenamed(actor: key, newName: 'bob'),
    PeerRemoved(actor: key),
  ]) {
    test('${event.runtimeType} survives a codec round trip', () {
      final decoded = codec.decode(codec.encode(event));
      expect(decoded.actor, key);
      switch (event) {
        case PeerAdded(:final name):
          expect((decoded as PeerAdded).name, name);
        case PeerRenamed(:final newName):
          expect((decoded as PeerRenamed).newName, newName);
        case PeerRemoved():
          expect(decoded, isA<PeerRemoved>());
      }
    });
  }

  for (final type in ['unknown', 'add', 'rename']) {
    test('rejects invalid $type payload', () {
      final bytes = utf8.encode(
        jsonEncode({'actor': key.toString(), 'type': type}),
      );
      expect(() => codec.decode(bytes), throwsFormatException);
    });
  }

  test('replicated creation includes the initial name', () async {
    await a.addPeer(peer('phone'));
    final events = await a.replication().getEventsToReplicate(Dvv.zero());
    await b.replication().addReplicatedEvent(events.single);
    expect((await b.query).allPeers().single.name, 'phone');
  });

  test('active peers contains the added key', () async {
    await a.addPeer(peer('phone'));
    expect((await a.query).activePeers(), [key]);
  });

  test('reopening restores renamed and removed peers', () async {
    await a.addPeer(peer('phone'));
    await a.renamePeer(key, 'tablet');
    await a.removePeer(key);
    final query = await Peering(eventLog: log, actor: first).query;
    expect(query.activePeers(), isEmpty);
    expect(query.allPeers().single.name, 'tablet');
    expect(query.allPeers().single.removed, isTrue);
  });

  test('a known duplicate leaves the log position unchanged', () async {
    await a.addPeer(peer('phone'));
    await expectLater(a.addPeer(peer('other')), throwsException);
    expect(a.replication().currentDvv, Dvv({first: 1}));
  });

  test('a removed peer cannot be added again', () async {
    await a.addPeer(peer('phone'));
    await a.removePeer(key);
    await expectLater(a.addPeer(peer('other')), throwsException);
    expect(a.replication().currentDvv, Dvv({first: 2}));
  });

  test('a second creation from another writer is rejected', () async {
    await a.addPeer(peer('first'));
    await b.addPeer(peer('second'));
    await expectLater(replicate(b, a), throwsException);
    expect((await a.query).allPeers().single.name, 'first');
    expect(a.replication().currentDvv, Dvv({first: 1}));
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
