import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:cqrs/cqrs_test_utils.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';
import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';

import 'sync_test_utils.dart';

void main() {
  test('memory transport retains peers when commands restart', () async {
    final network = MemoryTransportNetwork();
    final a = network.createTransport(actor: 'a');
    final b = network.createTransport(actor: 'b');
    addTearDown(() async {
      await Future.wait([a.close(), b.close()]);
    });
    final aPeers = <PeerTransport>[];
    final bPeers = <PeerTransport>[];
    final stores = [MemoryEventStore(), MemoryEventStore()];
    final sessions = <ReplicationSessionContext<CommandReplicationMessage>>[];

    void startReplication(
      MemoryTransport transport,
      MemoryEventStore store,
      List<PeerTransport> peers,
    ) {
      transport.peerTransports.listen((peer) {
        peers.add(peer);
        final multiplexer = ProtocolMultiplexer(peer.channel);
        multiplexer.sessions('commands').listen((channel) {
          if (!identical(channel, multiplexer.channel('commands'))) return;
          final ctx = ReplicationSessionContext(
            peer: PublicKey.staticValue(peer.actor == 'a' ? 1 : 2),
            channel: channel,
            factory: CommandReplicationFactory(
              eventStore: store,
              logger: const NoopLogger(),
            ),
          );
          ctx.start();
          sessions.add(ctx);
        });
      });
    }

    startReplication(a, stores[0], aPeers);
    startReplication(b, stores[1], bPeers);
    final first = command('a', 1);
    await stores[0].addStoredCommand(first);
    await Future.wait([a.start(), b.start()]);
    await flushMessages();
    expect(aPeers, hasLength(1));
    expect(bPeers, hasLength(1));
    expect(
      EventStoreTestUtils.commandFields(
        await stores[1].getStoredCommand(first.commandId),
      ),
      EventStoreTestUtils.commandFields(first),
    );
    sessions.first.close();
    await Future.wait(sessions.take(2).map((ctx) => ctx.done));
    await flushMessages();
    expect(sessions, hasLength(4));
    expect(aPeers, hasLength(1));
    expect(bPeers, hasLength(1));
    final second = command('b', 1);
    await stores[1].addStoredCommand(second);
    await flushMessages();
    expect(
      EventStoreTestUtils.commandFields(
        await stores[0].getStoredCommand(second.commandId),
      ),
      EventStoreTestUtils.commandFields(second),
    );
    await Future.wait([a.close(), b.close()]);
    await Future.wait(sessions.map((ctx) => ctx.done));
  });
}

StoredCommand command(String actor, int sequence) => StoredCommand(
  blobs: const [],
  commandId: CommandId(actor, sequence),
  dependency: CommandDependency(),
  occuredAt: DateTime.utc(2026),
  events: [
    StoredCommandEvent(
      streamPath: actor,
      encodedEvent: EncodedEvent(
        kind: 'test',
        bytes: Uint8List.fromList([sequence]),
      ),
      occuredAt: DateTime.utc(2026),
    ),
  ],
);
