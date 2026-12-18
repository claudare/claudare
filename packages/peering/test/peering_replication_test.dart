import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

void main() {
  const codec = PeeringReplicationMessageCodec();
  final local = PublicKey.staticValue(1);
  final remote = PublicKey.staticValue(2);

  test('the codec preserves a complete snapshot', () async {
    final peering = await Peering.create(MemoryPeeringStore(), local);
    await peering.changeName('Phone');
    final state = peering.getReplicationData();
    final decoded = codec.decode(
      codec.encode(PeeringReplicationMessageState(state)),
    ) as PeeringReplicationMessageState;
    expect(decoded.state.toBytes(), state.toBytes());
  });

  test('the codec rejects invalid snapshot bytes', () {
    expect(
      () => codec.decode(utf8.encode('{"type":"state","state":"!"}')),
      throwsFormatException,
    );
  });

  test(
    'a session publishes the initial state and merges remote changes',
    () async {
      final peering = await Peering.create(MemoryPeeringStore(), local);
      final other = await Peering.create(MemoryPeeringStore(), remote);
      await peering.mergeReplicationData(other.getReplicationData());
      await other.changeName('Tablet');
      final wire = StreamChannelController<Uint8List>();
      final initial = Completer<PeeringReplicationMessage>();
      final messages = wire.foreign.stream.listen(
        (bytes) => initial.complete(codec.decode(bytes)),
      );
      addTearDown(messages.cancel);
      final session = PeeringReplicationSession(
        peering: peering,
        peer: remote,
        channel: wire.local,
      );
      final running = session.run();
      addTearDown(session.close);
      expect(await initial.future, isA<PeeringReplicationMessageState>());
      final committed = peering.changes.first;
      wire.foreign.sink.add(
        codec.encode(
          PeeringReplicationMessageState(other.getReplicationData()),
        ),
      );
      expect(await committed, remote);
      expect(peering.activePeers.single.name, 'Tablet');
      await session.close();
      await running;
    },
  );

  test('failed persistence publishes no change', () async {
    final store = _FailingStore();
    final peering = await Peering.create(store, local);
    final changes = <PublicKey>[];
    final subscription = peering.changes.listen(changes.add);
    addTearDown(subscription.cancel);
    store.fail = true;
    await expectLater(peering.changeName('Unsaved'), throwsException);
    expect(changes, isEmpty);
  });
}

class _FailingStore extends MemoryPeeringStore {
  bool fail = false;

  @override
  Future<void> set(PeeringState value) async {
    if (fail) throw Exception('Write failed');
    await super.set(value);
  }
}
