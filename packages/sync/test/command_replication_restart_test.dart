import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';
import 'package:transport_test/transport_test.dart';

import 'sync_test_utils.dart';

void main() {
  test('a0 can recover through b while a1 keeps replicating', () async {
    final network = MemoryTransportNetwork();
    final clock = TestClock();
    final identities = [
      for (var i = 0; i < 3; i++)
        await Peering.create(MemoryPeeringStore(), PublicKey.staticValue(i)),
    ];
    for (final identity in identities) {
      for (final other in identities) {
        if (identity != other) {
          await identity.mergeReplicationData(other.getReplicationData());
        }
      }
    }

    Connectivity start(int key, MemoryTransport transport, _Store store) {
      const logger = NoopLogger();
      final connectivity = Connectivity(
        peering: identities[key],
        createTransport: () => transport,
        logger: logger,
        timeProvider: clock,
        timerFactory: clock.schedule,
      );
      final coordinator = SyncCoordinator(
        connectivity: connectivity,
        eventStore: store,
        logger: logger,
        timerFactory: clock.schedule,
      );
      addTearDown(connectivity.close);
      addTearDown(coordinator.close);
      coordinator.start();
      connectivity.start();
      return connectivity;
    }

    final a0 = _Store();
    final a1 = _Store();
    final b = _Store();
    final a0Transport = network.createTransport(actor: 'a0');
    final hub = start(2, network.createTransport(actor: 'b'), b);
    final first = start(0, a0Transport, a0);
    await flushMessages();
    await a0Transport.disableDiscovery();
    final second = start(1, network.createTransport(actor: 'a1'), a1);
    await flushMessages();
    expect(first.snapshot.activePeers, [identities[2].ownPublicKey]);
    expect(second.snapshot.activePeers, [identities[2].ownPublicKey]);

    final delayed = _command('a0');
    b.reject = delayed.commandId;
    await a0.addStoredCommand(delayed);
    await flushMessages();
    expect(hub.snapshot.lastFailure, 'Sync command replication failed');
    expect(hub.snapshot.activePeers, hasLength(2));
    final immediate = _command('a1');
    await a1.addStoredCommand(immediate);
    await flushMessages();
    expect(await b.getStoredCommand(immediate.commandId), isNotNull);
    expect(await b.getStoredCommand(delayed.commandId), isNull);

    b.reject = null;
    await clock.elapse(SyncDefaults.reconnectInterval);
    expect(await a1.getStoredCommand(delayed.commandId), isNotNull);
    expect(await a0.getStoredCommand(immediate.commandId), isNotNull);
    expect(a0.stateReads, 2);
    expect(a1.stateReads, 1);
  });
}

class _Store extends MemoryEventStore {
  CommandId? reject;
  int stateReads = 0;

  @override
  Future<EventDatabaseState> getState() {
    stateReads++;
    return super.getState();
  }

  @override
  Future<void> addStoredCommand(StoredCommand command) async {
    if (command.commandId == reject) throw Exception('write failed');
    await super.addStoredCommand(command);
  }
}

StoredCommand _command(String actor) => StoredCommand(
  blobs: const [],
  commandId: CommandId(actor, 1),
  dependency: CommandDependency(),
  occuredAt: DateTime.utc(2026),
  events: [
    StoredCommandEvent(
      streamPath: actor,
      encodedEvent: EncodedEvent(kind: 'test', bytes: Uint8List.fromList([1])),
      occuredAt: DateTime.utc(2026),
    ),
  ],
);
