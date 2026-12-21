import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';

void main() {
  const codec = PeeringReplicationMessageCodec();
  final local = PublicKey.staticValue(1);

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
      final remote = PublicKey.staticValue(2);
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
      final ctx = ReplicationSessionContext(peer: remote, channel: wire.local);
      ctx.start(PeeringReplicationFactory(peering));
      addTearDown(() {
        ctx.close();
        return ctx.done;
      });
      expect(await initial.future, isA<PeeringReplicationMessageState>());
      final committed = peering.changes.first;
      wire.foreign.sink.add(
        codec.encode(
          PeeringReplicationMessageState(other.getReplicationData()),
        ),
      );
      expect(await committed, remote);
      expect(peering.activePeers.single.name, 'Tablet');
    },
  );
}
