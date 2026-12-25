import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';

void main() {
  final codec = PeeringReplicationMessageCodec();
  final local = PublicKey.staticValue(1);

  test('the codec preserves a complete snapshot', () async {
    final peering = await Peering.create(MemoryPeeringStore(), local);
    await peering.changeName('Phone');
    final state = peering.getReplicationData();
    final decoded = codec.fromBinary(
      codec.toBinary(PeeringReplicationMessage(state)),
    );
    final stateCodec = PeeringStateBinaryCodec();
    expect(stateCodec.toBinary(decoded.state), stateCodec.toBinary(state));
  });

  test('the codec rejects invalid snapshot bytes', () {
    expect(
      () => codec.fromBinary(Uint8List.fromList([0, 0, 2])),
      throwsFormatException,
    );
  });

  test(
    'a session publishes the initial state and merges remote changes',
    () async {
      final remote = PublicKey.staticValue(2);
      final peering = await Peering.create(MemoryPeeringStore(), local);
      final other = await Peering.create(MemoryPeeringStore(), remote);
      await peering.mergeReplicationData(other.getReplicationData());
      await other.changeName('Tablet');
      final wire = StreamChannelController<Uint8List>();
      final initial = Completer<PeeringReplicationMessage>();
      final messages = wire.foreign.stream.listen(
        (bytes) => initial.complete(codec.fromBinary(bytes)),
      );
      addTearDown(messages.cancel);
      final ctx = ReplicationSessionContext(
        peer: remote,
        channel: wire.local,
        factory: PeeringReplicationFactory(peering),
      );
      ctx.start();
      addTearDown(() {
        ctx.close();
        return ctx.done;
      });
      expect(await initial.future, isA<PeeringReplicationMessage>());
      final committed = peering.changes.first;
      wire.foreign.sink.add(
        codec.toBinary(PeeringReplicationMessage(other.getReplicationData())),
      );
      expect(await committed, remote);
      expect(peering.activePeers.single.name, 'Tablet');
    },
  );
}
