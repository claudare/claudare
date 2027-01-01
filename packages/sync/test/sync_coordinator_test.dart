import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/src/session_message.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';
import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'sync_test_utils.dart';

void main() {
  test('only an unacknowledged protocol retries after the deadline', () async {
    final h = await _Harness.create();
    final peer = h.discover(ignore: 'commands');
    await flushMessages();
    expect(peer.numbers, {'commands': 1, 'peering': 1});
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(peer.numbers, {'commands': 2, 'peering': 1});
    expect(peer.closes.single.protocol, 'commands');
    expect(peer.closes.single.number, 1);
    peer.sendSession(const SessionMessageStartAck('commands', 1));
    await flushMessages();
    expect(h.store.stateReads, 0);
    peer.sendSession(const SessionMessageStartAck('commands', 2));
    await flushMessages();
    expect(h.store.stateReads, 1);
    expect(peer.peeringMessages, hasLength(1));
    expect(h.connectivity.snapshot.activePeers, hasLength(1));
  });

  test(
    'admission delivers records queued immediately after OK in order',
    () async {
      final h = await _Harness.create(start: false);
      final iterator = StreamIterator(h.connectivity.peerConnectionStream);
      addTearDown(iterator.cancel);
      h.connectivity.start();
      final remote = h.outgoing();
      final received = <Uint8List>[];
      remote.stream.listen(received.add);
      await flushMessages();
      expect(received, [h.identities.ownData.discoveryId.bytes]);
      expect(h.connectivity.snapshot.activePeers, isEmpty);
      remote.sink.add(ascii.encode('OK'));
      remote.sink.add(Uint8List.fromList([42]));
      remote.sink.add(Uint8List(0));
      expect(await iterator.moveNext(), isTrue);
      final channel = iterator.current.channel;
      expect(await channel.stream.take(2).toList(), [
        [42],
        [],
      ]);
      await remote.sink.done;
    },
  );

  test(
    'closing an admitted sink discards queued application records',
    () async {
      final h = await _Harness.create(start: false);
      final peers = StreamIterator(h.connectivity.peerConnectionStream);
      addTearDown(peers.cancel);
      h.connectivity.start();
      final remote = h.outgoing();
      remote.sink.add(ascii.encode('OK'));
      remote.sink.add(Uint8List.fromList([42]));
      expect(await peers.moveNext(), isTrue);
      final channel = peers.current.channel;
      await channel.sink.close();
      expect(await channel.stream.toList(), isEmpty);
    },
  );

  test('an incoming peer receives plain OK before application data', () async {
    final h = await _Harness.create(start: false);
    final peers = StreamIterator(h.connectivity.peerConnectionStream);
    addTearDown(peers.cancel);
    h.connectivity.start();
    final remote = h.incoming();
    final received = <Uint8List>[];
    remote.stream.listen(received.add);
    remote.sink.add(Uuid4.staticValue(1).bytes);
    expect(await peers.moveNext(), isTrue);
    expect(peers.current.key, PublicKey.staticValue(1));
    peers.current.channel.sink.add(Uint8List.fromList([7]));
    await flushMessages();
    expect(received, [
      ascii.encode('OK'),
      [7],
    ]);
  });

  for (final (reason, record) in [
    ('truncated', Uint8List(15)),
    ('oversized', Uint8List(17)),
    ('unknown', Uuid4.staticValue(3).bytes),
    ('local', Uuid4.staticValue(0).bytes),
  ]) {
    test('a $reason discovery ID is closed without OK', () async {
      final h = await _Harness.create();
      final remote = h.incoming();
      remote.sink.add(record);
      expect(await remote.stream.toList(), isEmpty);
      expect(h.connectivity.snapshot.activePeers, isEmpty);
    });
  }

  test('an ambiguous incoming ID is closed without OK', () async {
    final h = await _Harness.create();
    final id = Uuid4.staticValue(1);
    final other = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(3),
      id,
    );
    await h.identities.mergeReplicationData(other.getReplicationData());
    final remote = h.incoming();
    remote.sink.add(id.bytes);
    expect(await remote.stream.toList(), isEmpty);
  });

  for (final reply in ['ok', 'OK!', '']) {
    test('an invalid reply "$reply" prevents admission', () async {
      final h = await _Harness.create();
      final remote = h.outgoing();
      remote.sink.add(ascii.encode(reply));
      expect(await remote.stream.toList(), [
        h.identities.ownData.discoveryId.bytes,
      ]);
      expect(h.connectivity.snapshot.activePeers, isEmpty);
      expect(h.clock.activeTimers, 0);
    });
  }

  test('a silent peer expires without delaying other handshakes', () async {
    final h = await _Harness.create(
      reconnectInterval: const Duration(seconds: 2),
    );
    final silent = h.incoming();
    var closed = false;
    unawaited(silent.sink.done.then((_) => closed = true));
    final admitted = h.discover();
    await flushMessages();
    await h.clock.elapse(const Duration(seconds: 1));
    expect(closed, isFalse);
    expect(h.connectivity.snapshot.activePeers, {PublicKey.staticValue(1)});
    await h.clock.elapse(const Duration(seconds: 1));
    expect(closed, isTrue);
    expect(admitted.closed, isFalse);
    expect(h.transports.single.closes, 0);
    expect(h.clock.activeTimers, 0);
  });

  test('a handshake timeout retries only the dialed peer', () async {
    final h = await _Harness.create();
    final transport = h.transports.single;
    final admitted = h.discover(id: Uuid4.staticValue(2));
    final silent = h.outgoing();
    await flushMessages();
    expect(transport.allowed, {Uuid4.staticValue(1)});

    await h.clock.elapse(SyncDefaults.reconnectInterval);
    await silent.sink.done;
    expect(transport.allowed, isEmpty);
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(transport.allowed, {Uuid4.staticValue(1)});
    expect(h.clock.activeTimers, 0);
    expect(admitted.closed, isFalse);
    expect(transport.closes, 0);
  });

  test('peer closure before OK retries after one interval', () async {
    final h = await _Harness.create();
    final remote = h.outgoing();
    await flushMessages();
    await remote.sink.close();
    await flushMessages();
    expect(h.transports.single.allowed, {Uuid4.staticValue(2)});
    expect(h.clock.activeTimers, 1);
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(
      h.transports.single.allowed,
      unorderedEquals([Uuid4.staticValue(1), Uuid4.staticValue(2)]),
    );
    expect(h.clock.activeTimers, 0);
    expect(h.connectivity.snapshot.activePeers, isEmpty);
  });

  test('removing a peer cancels its pending discovery retry', () async {
    final h = await _Harness.create();
    h.outgoing();
    await flushMessages();
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(h.clock.activeTimers, 1);
    await h.identities.removePeer(PublicKey.staticValue(1));
    await flushMessages();
    expect(h.clock.activeTimers, 0);
    expect(h.transports.single.allowed, {Uuid4.staticValue(2)});
  });

  test('a failed handshake stream closes only its candidate', () async {
    final h = await _Harness.create();
    final channel = StreamChannelController<Uint8List>();
    h.transports.single.discovery.add(CandidateConnection(channel.local));
    channel.foreign.sink.addError(Exception('private data'));
    expect(await channel.foreign.stream.toList(), isEmpty);
    expect(h.connectivity.snapshot.activePeers, isEmpty);
    expect(h.transports.single.closes, 0);
    expect(h.clock.activeTimers, 0);
  });

  test('removal closes an outgoing candidate still waiting for OK', () async {
    final h = await _Harness.create();
    final remote = h.outgoing();
    await flushMessages();
    await h.identities.removePeer(PublicKey.staticValue(1));
    await remote.sink.done;
    expect(h.connectivity.snapshot.activePeers, isEmpty);
    expect(h.clock.activeTimers, 0);
  });

  test('transport retirement closes unidentified candidates', () async {
    final h = await _Harness.create();
    final remote = h.incoming();
    await flushMessages();
    h.transports.single.discovery.addError(Exception('offline'));
    await remote.sink.done;
    expect(h.connectivity.snapshot.connection, ConnectionState.reconnecting);
    expect(h.clock.activeTimers, 1);
  });

  test(
    'opposite dials keep the connection started by the lower discovery ID',
    () async {
      final low = await _Harness.create();
      final high = await _Harness.create(ownKey: 1);
      final preferred = createMemoryPeerPair(
        high.identities.ownData.discoveryId,
      );
      final duplicate = createMemoryPeerPair(
        low.identities.ownData.discoveryId,
      );
      high.transports.single.discovery.add(duplicate.first);
      low.transports.single.discovery.add(preferred.first);
      low.transports.single.discovery.add(duplicate.second);
      high.transports.single.discovery.add(preferred.second);
      await flushMessages();
      await duplicate.first.channel.sink.done;
      expect(low.connectivity.snapshot.activePeers, {
        high.identities.ownPublicKey,
      });
      expect(high.connectivity.snapshot.activePeers, {
        low.identities.ownPublicKey,
      });
      await preferred.first.channel.sink.close();
      await flushMessages();
      expect(high.connectivity.snapshot.activePeers, isEmpty);
    },
  );

  test('an incoming duplicate receives no OK for an admitted peer', () async {
    final h = await _Harness.create();
    final admitted = h.discover();
    await flushMessages();
    final remote = h.incoming();
    remote.sink.add(Uuid4.staticValue(1).bytes);
    expect(await remote.stream.toList(), isEmpty);
    expect(admitted.closed, isFalse);
  });

  test('a duplicate cannot replace an idle connection', () async {
    final h = await _Harness.create();
    final first = h.discover();
    final duplicate = h.discover();
    await flushMessages();
    await h.clock.elapse(const Duration(minutes: 5));
    expect(duplicate.closed, isTrue);
    expect(duplicate.starts, isEmpty);
    expect(first.closed, isFalse);
    expect(first.numbers['commands'], 1);
    expect(h.connectivity.snapshot.activePeers, hasLength(1));
  });

  test('losing a peer restores only its discovery ID', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    h.discover(id: Uuid4.staticValue(2));
    await flushMessages();
    final transport = h.transports.single;
    expect(transport.ownId, h.identities.ownData.discoveryId);
    expect(transport.allowed, isEmpty);
    await peer.channel.foreign.sink.close();
    await flushMessages();
    expect(transport.allowed, {Uuid4.staticValue(1)});
  });

  test('discovery excludes a shared ID until it identifies one peer', () async {
    final h = await _Harness.create();
    final shared = Uuid4.staticValue(1);
    final other = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(3),
      shared,
    );
    await h.identities.mergeReplicationData(other.getReplicationData());
    await flushMessages();
    expect(h.transports.single.allowed, {Uuid4.staticValue(2)});

    await h.identities.removePeer(other.ownPublicKey);
    await flushMessages();
    expect(
      h.transports.single.allowed,
      unorderedEquals([shared, Uuid4.staticValue(2)]),
    );
  });

  test('discovery changes wait for the pending filter update', () async {
    final h = await _Harness.create();
    await flushMessages();
    final transport = h.transports.single;
    final pending = Completer<void>();
    transport.discoveryDelay = pending.future;
    h.discover();
    await flushMessages();
    h.discover(id: Uuid4.staticValue(2));
    await flushMessages();
    expect(transport.allowed, {Uuid4.staticValue(2)});
    pending.complete();
    await flushMessages();
    expect(transport.allowed, isEmpty);
  });

  test(
    'stale data and close frames cannot affect a restarted session',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      await flushMessages();
      peer.sendSession(const SessionMessageClose('commands', 1));
      await flushMessages();
      await h.clock.elapse(SyncDefaults.reconnectInterval);
      expect(peer.numbers, {'commands': 2, 'peering': 1});
      peer.sendSession(SessionMessageData('commands', 1, Uint8List(0)));
      peer.sendSession(const SessionMessageClose('commands', 1));
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(await h.store.getStoredCommand(_command().commandId), isNotNull);
      expect(h.activeReplicationTimers, 0);
    },
  );

  test('the larger key cannot replace a running session', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    await flushMessages();
    peer.sendSession(const SessionMessageStart('commands', 2));
    peer.send(CommandReplicationMessageCommand(_command()));
    await flushMessages();
    expect(peer.acks, isEmpty);
    expect(peer.messages.last, isA<CommandReplicationMessageCommandAdvanced>());
  });

  test('a truncated session frame leaves running protocols active', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    await flushMessages();
    peer.channel.foreign.sink.add(Uint8List(0));
    peer.send(CommandReplicationMessageCommand(_command()));
    await flushMessages();
    expect(peer.messages.last, isA<CommandReplicationMessageCommandAdvanced>());
    expect(peer.closes, isEmpty);
    expect(h.activeReplicationTimers, 0);
  });

  test('a replacement connection starts numbering again at one', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    await flushMessages();
    peer.sendSession(const SessionMessageClose('commands', 1));
    await flushMessages();
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(peer.numbers['commands'], 2);
    await peer.channel.foreign.sink.close();
    final replacement = h.discover();
    await flushMessages();
    expect(peer.closed, isTrue);
    expect(replacement.numbers, {'commands': 1, 'peering': 1});
  });

  test('commands #1 on two connections restart independently', () async {
    final b = await _Harness.create(ownKey: 2);
    final a0 = b.discover(id: Uuid4.staticValue(0));
    final a1 = b.discover(id: Uuid4.staticValue(1));
    await flushMessages();
    expect(a0.starts, isEmpty);
    expect(a1.starts, isEmpty);
    a0.start('commands', 1);
    a1.start('commands', 1);
    await flushMessages();
    expect(a0.acks.single.number, 1);
    expect(a1.acks.single.number, 1);
    a0.sendData('commands', Uint8List(0));
    await flushMessages();
    expect(a0.closes.single.protocol, 'commands');
    expect(a0.closes.single.number, 1);
    expect(a1.closes, isEmpty);
    await b.clock.elapse(SyncDefaults.reconnectInterval);
    expect(a0.starts, isEmpty);
    a0.start('commands', 2);
    a0.sendSession(const SessionMessageStart('commands', 1));
    await flushMessages();
    expect(a0.acks.map((ack) => ack.number), [1, 2]);
    expect(a1.acks.map((ack) => ack.number), [1]);
    a0.send(CommandReplicationMessageCommand(_command(actor: 'a0')));
    a1.send(CommandReplicationMessageCommand(_command(actor: 'a1')));
    await flushMessages();
    expect(await b.store.getStoredCommand(CommandId('a0', 1)), isNotNull);
    expect(await b.store.getStoredCommand(CommandId('a1', 1)), isNotNull);
    expect(b.connectivity.snapshot.activePeers, hasLength(2));
  });

  test(
    'the remote coordinator receives its removal before disconnection',
    () async {
      final first = await _Harness.create();
      final second = await _Harness.create(ownKey: 1);
      final pair = createMemoryPeerPair(second.identities.ownData.discoveryId);
      first.transports.single.discovery.add(pair.first);
      second.transports.single.discovery.add(pair.second);
      await flushMessages();
      await first.identities.removePeer(second.identities.ownPublicKey);
      await flushMessages();
      expect(second.identities.isRemoved, isTrue);
      expect(second.connectivity.snapshot.connection, ConnectionState.idle);
      expect(first.connectivity.snapshot.activePeers, isEmpty);
    },
  );

  test('blob sessions serve stored bytes on request', () async {
    final blobs = MemoryBlobStore();
    final h = await _Harness.create(blobStore: blobs);
    final peer = h.discover();
    await flushMessages();
    await blobs.save('id', Uint8List.fromList([1]));
    await flushMessages();
    expect(peer.blobMessages, isEmpty);
    peer.sendBlob(const BlobReplicationMessageRequest(blobId: 'id'));
    await flushMessages();
    expect(peer.blobMessages.last, isA<BlobReplicationMessageData>());
  });

  test('blob failures restart independently of command sessions', () async {
    final h = await _Harness.create(blobStore: MemoryBlobStore());
    final peer = h.discover();
    await flushMessages();
    final commands = peer.messages.length;
    peer.sendBlob(const BlobReplicationMessageMissing(blobId: 'unsolicited'));
    await flushMessages();
    expect(h.connectivity.snapshot.lastFailure, 'Sync blob replication failed');
    expect(h.connectivity.snapshot.activePeers, hasLength(1));
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(peer.numbers, {'commands': 1, 'blobs': 2, 'peering': 1});
    expect(peer.messages, hasLength(commands));
    peer.sendBlob(const BlobReplicationMessageRequest(blobId: 'absent'));
    await flushMessages();
    expect(peer.blobMessages.last, isA<BlobReplicationMessageMissing>());
  });

  test('a command failure keeps a peer with blob storage active', () async {
    final h = await _Harness.create(blobStore: MemoryBlobStore());
    h.store.readState = () async => throw Exception('unavailable');
    h.discover();
    await flushMessages();
    expect(h.connectivity.snapshot.activePeers, hasLength(1));
    expect(
      h.connectivity.snapshot.lastFailure,
      'Sync command replication failed',
    );
  });

  test('a peer without blob storage rejects only the blob session', () async {
    final h = await _Harness.create(ownKey: 2);
    final peer = h.discover();
    await flushMessages();
    peer.start('blobs', 1);
    peer.start('commands', 1);
    await flushMessages();
    expect(peer.closes.single.protocol, 'blobs');
    expect(peer.closes.single.reason, SessionCloseReason.unsupported);

    final command = _command();
    peer.send(CommandReplicationMessageCommand(command));
    await flushMessages();
    expect(await h.store.getStoredCommand(command.commandId), isNotNull);
  });

  test('the initiator does not retry an unsupported protocol', () async {
    final h = await _Harness.create(blobStore: MemoryBlobStore());
    final peer = h.discover(ignore: 'blobs');
    await flushMessages();
    peer.sendSession(
      const SessionMessageClose(
        'blobs',
        1,
        reason: SessionCloseReason.unsupported,
      ),
    );
    await flushMessages();
    await h.clock.elapse(SyncDefaults.reconnectInterval * 2);
    expect(peer.numbers, {'commands': 1, 'blobs': 1, 'peering': 1});
    expect(h.activeReplicationTimers, 0);
    expect(peer.closed, isFalse);
  });

  test('failure timestamps update only when a new failure occurs', () async {
    final h = await _Harness.create();
    await flushMessages();
    expect(h.connectivity.snapshot.lastFailureAt, isNull);
    await h.clock.elapse(const Duration(seconds: 3));
    h.transports.last.discovery.addError(Exception('offline'));
    await flushMessages();
    final firstFailureAt = h.clock.now();
    expect(h.connectivity.snapshot.lastFailureAt, firstFailureAt);

    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(h.connectivity.snapshot.connection, ConnectionState.connected);
    expect(h.connectivity.snapshot.lastFailureAt, firstFailureAt);

    h.transports.last.discovery.addError(Exception('offline again'));
    await flushMessages();
    expect(h.connectivity.snapshot.lastFailureAt, h.clock.now());
    expect(h.connectivity.snapshot.lastFailureAt, isNot(firstFailureAt));
  });

  for (final interval in [Duration.zero, const Duration(seconds: -1)]) {
    test('rejects nonpositive reconnect interval $interval', () async {
      await expectLater(
        _Harness.create(reconnectInterval: interval),
        throwsArgumentError,
      );
    });
  }

  for (final hangs in [false, true]) {
    test('retries at ten-second intervals when startup hangs=$hangs', () async {
      final h = await _Harness.create(start: false);
      final pending = <Completer<void>>[];
      h.onStart = () {
        if (!hangs) return Future.error(Exception('offline'));
        final attempt = Completer<void>();
        pending.add(attempt);
        return attempt.future;
      };
      h.connectivity.start();
      expect(h.connectivity.snapshot.connection, ConnectionState.connecting);
      await flushMessages();
      expect(h.attempts, 1);
      for (final attempts in [2, 3]) {
        await h.clock.elapse(const Duration(seconds: 9));
        expect(h.attempts, attempts - 1);
        await h.clock.elapse(const Duration(seconds: 1));
        expect(h.attempts, attempts);
        expect(
          h.connectivity.snapshot.connection,
          ConnectionState.reconnecting,
        );
        expect(h.transports[attempts - 2].closes, greaterThanOrEqualTo(1));
      }
      if (hangs) {
        expect(
          h.connectivity.snapshot.lastFailure,
          'Sync connection attempt timed out',
        );
      }
      h.onStart = null;
      await h.clock.elapse(const Duration(seconds: 10));
      expect(h.attempts, 4);
      expect(h.connectivity.snapshot.connection, ConnectionState.connected);
      for (final attempt in pending) {
        attempt.complete();
      }
      await flushMessages();
      expect(h.transports.last.closes, 0);
      await h.clock.elapse(const Duration(seconds: 30));
      expect(h.attempts, 4);
      expect(h.clock.activeTimers, 0);
    });
  }

  test('late startup failure keeps the original attempt deadline', () async {
    final h = await _Harness.create(start: false);
    final starting = Completer<void>();
    h.onStart = () => starting.future;
    h.connectivity.start();
    await h.clock.elapse(const Duration(seconds: 7));
    starting.completeError(Exception('offline'));
    await flushMessages();
    h.onStart = null;
    await h.clock.elapse(const Duration(seconds: 3));
    expect(h.attempts, 2);
    expect(h.connectivity.snapshot.connection, ConnectionState.connected);
  });

  test(
    'diagnostics follow connection recovery and retain the last failure',
    () async {
      final h = await _Harness.create(start: false);
      final snapshots = <ConnectivitySnapshot>[];
      final subscription = h.connectivity.changes.listen(snapshots.add);
      addTearDown(subscription.cancel);
      expect(h.connectivity.snapshot.connection, ConnectionState.idle);
      h.connectivity.start();
      expect(h.connectivity.snapshot.connection, ConnectionState.connecting);
      await flushMessages();
      expect(h.connectivity.snapshot.connection, ConnectionState.connected);

      h.transports.single.discovery.addError(Exception('private data'));
      await flushMessages();
      expect(h.connectivity.snapshot.connection, ConnectionState.reconnecting);
      final failure = h.connectivity.snapshot.lastFailure;
      expect(failure, 'Sync transport ended; scheduling reconnect');
      await h.clock.elapse(const Duration(seconds: 10));
      expect(h.connectivity.snapshot.connection, ConnectionState.connected);
      expect(h.connectivity.snapshot.lastFailure, failure);
      await h.connectivity.close();
      await flushMessages();
      expect(snapshots.map((s) => s.connection), [
        ConnectionState.connecting,
        ConnectionState.connected,
        ConnectionState.reconnecting,
        ConnectionState.reconnecting,
        ConnectionState.connected,
        ConnectionState.closed,
      ]);
    },
  );

  test(
    'diagnostics include admitted peers until their connection closes',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      await flushMessages();
      final admitted = h.connectivity.snapshot;
      expect(admitted.activePeers, {h.identities.activePeers.first.publicKey});
      expect(() => admitted.activePeers.clear(), throwsUnsupportedError);
      await peer.channel.foreign.sink.close();
      await flushMessages();
      expect(h.connectivity.snapshot.activePeers, isEmpty);
      expect(admitted.activePeers, hasLength(1));
    },
  );

  test('local removal closes transport and cancels pending recovery', () async {
    final h = await _Harness.create(start: false);
    final startup = Completer<void>();
    h.onStart = () => startup.future;
    h.connectivity.start();
    final peer = h.discover();
    await flushMessages();
    final remote = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(1),
    );
    await remote.removePeer(h.identities.ownPublicKey);
    await h.identities.mergeReplicationData(remote.getReplicationData());
    await flushMessages();
    expect(peer.closed, isTrue);
    expect(h.transports.single.closes, 1);
    expect(h.connectivity.snapshot.connection, ConnectionState.idle);
    await h.clock.elapse(h.connectivity.reconnectInterval);
    expect(h.attempts, 1);
    startup.complete();
  });

  test(
    'membership changes refresh the discovery filter on the same transport',
    () async {
      final h = await _Harness.create();
      await flushMessages();
      final transport = h.transports.single;
      expect(transport.ownId, h.identities.ownData.discoveryId);
      expect(
        transport.allowed,
        unorderedEquals([Uuid4.staticValue(1), Uuid4.staticValue(2)]),
      );
      await h.identities.removePeer(PublicKey.staticValue(1));
      await flushMessages();
      expect(transport.allowed, {Uuid4.staticValue(2)});
      final peer = await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(3),
      );
      await h.identities.mergeReplicationData(peer.getReplicationData());
      await flushMessages();
      expect(h.transports.single, same(transport));
      expect(
        transport.allowed,
        unorderedEquals([Uuid4.staticValue(2), peer.ownData.discoveryId]),
      );
    },
  );

  test('unknown peers never appear in diagnostics', () async {
    final h = await _Harness.create();
    h.discover(id: Uuid4.staticValue(3));
    await flushMessages();
    expect(h.connectivity.snapshot.activePeers, isEmpty);
    expect(h.connectivity.snapshot.lastFailure, isNull);
  });

  test('replication failures appear without exposing raw errors', () async {
    final h = await _Harness.create();
    h.store.readState = () async => throw Exception('private data');
    h.discover();
    await flushMessages();
    expect(
      h.connectivity.snapshot.lastFailure,
      'Sync command replication failed',
    );
    expect(h.connectivity.snapshot.activePeers, hasLength(1));
  });

  test('close publishes a final snapshot and closes diagnostics', () async {
    final h = await _Harness.create();
    h.discover();
    await flushMessages();
    final snapshots = h.connectivity.changes.toList();
    await h.connectivity.close();
    expect(h.connectivity.snapshot.connection, ConnectionState.closed);
    expect(h.connectivity.snapshot.activePeers, isEmpty);
    expect((await snapshots).last.connection, ConnectionState.closed);
  });

  test('known peers exchange stored commands through the codec', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    await flushMessages();
    expect(peer.messages.single, isA<CommandReplicationMessageDependency>());

    final command = _command();
    peer.send(CommandReplicationMessageCommand(command));
    await flushMessages();

    expect(await h.store.getStoredCommand(command.commandId), isNotNull);
    expect(peer.messages.last, isA<CommandReplicationMessageCommandAdvanced>());
    await h.store.addStoredCommand(_command(actor: 'local'));
    peer.send(CommandReplicationMessageDependency(CommandDependency()));
    await flushMessages();
    expect(peer.messages.last, isA<CommandReplicationMessageCommand>());
    expect(peer.closed, isFalse);
  });

  test('unknown peers are closed without starting replication', () async {
    final h = await _Harness.create();
    final peer = h.discover(id: Uuid4.staticValue(3));
    await flushMessages();
    expect(peer.closed, isTrue);
    expect(peer.messages, isEmpty);
  });

  test(
    'the next connection admits a newly trusted peer without restarting',
    () async {
      final h = await _Harness.create();
      final key = PublicKey.staticValue(3);
      final rejected = h.discover(id: Uuid4.staticValue(3));
      await flushMessages();
      expect(rejected.closed, isTrue);
      await h.identities.mergeReplicationData(
        (await Peering.create(
          MemoryPeeringStore(),
          key,
          Uuid4.staticValue(3),
        )).getReplicationData(),
      );
      final admitted = h.discover(id: Uuid4.staticValue(3));
      await flushMessages();
      expect(
        admitted.messages.single,
        isA<CommandReplicationMessageDependency>(),
      );
      expect(h.connectivity.snapshot.activePeers, {key});
    },
  );

  test(
    'identity removal sends a snapshot before closing only the removed peer',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      final other = h.discover(id: Uuid4.staticValue(2));
      await flushMessages();
      peer.peeringMessages.clear();
      other.peeringMessages.clear();
      final key = PublicKey.staticValue(1);
      await h.identities.removePeer(key);
      await flushMessages();
      expect(peer.closed, isTrue);
      expect(other.closed, isFalse);
      final removed = await Peering.create(MemoryPeeringStore(), key);
      await removed.mergeReplicationData(peer.peeringMessages.single.state);
      expect(removed.isRemoved, isTrue);
      expect(other.peeringMessages, hasLength(1));
    },
  );

  test(
    'peering forwards a committed snapshot without echoing to its sender',
    () async {
      final h = await _Harness.create();
      final sender = h.discover();
      final other = h.discover(id: Uuid4.staticValue(2));
      await flushMessages();
      expect(sender.peeringMessages, hasLength(1));
      expect(other.peeringMessages, hasLength(1));
      final source = await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(1),
      );
      await source.changeName('Renamed');
      final message = PeeringReplicationMessage(source.getReplicationData());
      sender.sendPeering(message);
      sender.sendPeering(message);
      await flushMessages();
      expect(sender.peeringMessages, hasLength(1));
      final receiver = await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(2),
      );
      await receiver.mergeReplicationData(
        other.peeringMessages.skip(1).single.state,
      );
      expect(
        receiver.activePeers
            .singleWhere((peer) => peer.publicKey == source.ownPublicKey)
            .name,
        'Renamed',
      );
    },
  );

  test(
    'a malformed snapshot restarts peering without closing commands',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      await flushMessages();
      peer.sendData('peering', utf8.encode('invalid'));
      await flushMessages();
      expect(
        h.connectivity.snapshot.lastFailure,
        'Sync peering replication failed',
      );
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(
        peer.messages.last,
        isA<CommandReplicationMessageCommandAdvanced>(),
      );
      await h.clock.elapse(h.coordinator.reconnectInterval);
      expect(peer.peeringMessages, hasLength(2));
    },
  );

  test('identity removal blocks a later admission', () async {
    final h = await _Harness.create();
    h.discover();
    await flushMessages();
    for (final peer in h.identities.activePeers) {
      await h.identities.removePeer(peer.publicKey);
    }
    final replacement = h.discover();
    await flushMessages();
    expect(replacement.closed, isTrue);
    expect(replacement.messages, isEmpty);
  });

  for (final cause in ['factory', 'startup', 'stream error', 'stream done']) {
    test('$cause schedules exactly one delayed replacement', () async {
      final h = await _Harness.create(start: false);
      final starting = Completer<void>();
      if (cause == 'factory') h.factoryFailure = Exception('private data');
      if (cause == 'startup') h.onStart = () => starting.future;
      h.connectivity.start();
      if (cause != 'factory') {
        final transport = h.transports.single;
        switch (cause) {
          case 'startup':
            starting.completeError(Exception('private data'));
          case 'stream error':
            transport.discovery.addError(Exception('private data'));
            transport.discovery.addError(Exception('private data'));
          case 'stream done':
            unawaited(transport.discovery.close());
        }
      }
      await flushMessages();
      expect(h.clock.activeTimers, 1);
      final attempts = h.attempts;
      await h.clock.elapse(const Duration(seconds: 9));
      expect(h.attempts, attempts);
      h.factoryFailure = null;
      h.onStart = null;
      await h.clock.elapse(const Duration(seconds: 1));
      expect(h.attempts, attempts + 1);
      expect(h.clock.activeTimers, 0);
      expect(h.transports.last.starts, 1);
      _expectSafeLogs(h.logger);
    });
  }

  test('recovery uses the configured interval', () async {
    final h = await _Harness.create(
      reconnectInterval: const Duration(seconds: 2),
    );
    h.transports.single.discovery.addError(Exception('disconnected'));
    await flushMessages();
    await h.clock.elapse(const Duration(seconds: 1));
    expect(h.attempts, 1);
    await h.clock.elapse(const Duration(seconds: 1));
    expect(h.attempts, 2);
  });

  test('late startup failure cannot restart a replacement transport', () async {
    final h = await _Harness.create(start: false);
    final starting = Completer<void>();
    h.onStart = () => starting.future;
    h.connectivity.start();
    h.transports.single.discovery.addError(Exception('disconnected'));
    await flushMessages();
    h.onStart = null;
    await h.clock.elapse(const Duration(seconds: 10));
    starting.completeError(StateError('late startup failure'));
    await flushMessages();
    expect(h.clock.activeTimers, 0);
    expect(h.transports.last.closes, 0);
  });

  test('a canceled startup timeout cannot restart the new proxy', () async {
    final h = await _Harness.create(start: false);
    final oldStartup = Completer<void>();
    h.onStart = () => oldStartup.future;
    h.connectivity.start();
    final staleTimeout = h.callbacks.single;
    final newStartup = Completer<void>();
    h.onStart = () => newStartup.future;
    await h.identities.updateProxyConfig(
      ProxyTransportConfig(url: 'wss://replacement.test', group: 'notes'),
    );
    await flushMessages();
    staleTimeout();
    oldStartup.complete();
    await flushMessages();
    expect(h.transports, hasLength(2));
    expect(h.transports.last.closes, 0);
    expect(h.clock.activeTimers, 1);
    newStartup.complete();
    await flushMessages();
    expect(h.connectivity.snapshot.connection, ConnectionState.connected);
  });

  test(
    'a newer snapshot with equivalent proxy settings keeps the transport',
    () async {
      final h = await _Harness.create(start: false);
      const url = 'wss://proxy.test';
      const group = 'notes';
      await h.identities.updateProxyConfig(
        ProxyTransportConfig(url: url, group: group),
      );
      h.connectivity.start();
      final remote = await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(1),
      );
      await remote.updateProxyConfig(
        ProxyTransportConfig(url: url, group: 'old'),
      );
      await remote.updateProxyConfig(
        ProxyTransportConfig(url: url, group: group),
      );
      final change = h.identities.changes.first;
      await h.identities.mergeReplicationData(
        remote.getReplicationData(),
        source: remote.ownPublicKey,
      );
      expect(await change, remote.ownPublicKey);
      await flushMessages();
      expect(h.transports.single.closes, 0);
    },
  );

  for (final failure in [
    Exception('private data'),
    StateError('private data'),
  ]) {
    test('replication failure $failure is contained to one session', () async {
      final h = await _Harness.create();
      final first = h.discover();
      final second = h.discover(id: h.identities.activePeers.last.discoveryId);
      await flushMessages();
      h.store.readState = () async => throw failure;
      await first.channel.foreign.sink.close();
      final failing = h.discover();
      await flushMessages();
      expect(first.closed, isTrue);
      expect(failing.closed, isFalse);
      expect(second.closed, isFalse);
      expect(h.transports.single.closes, 0);
      expect(h.activeReplicationTimers, 1);
      second.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(
        second.messages.last,
        isA<CommandReplicationMessageCommandAdvanced>(),
      );
      _expectSafeLogs(h.logger);
    });
  }

  test(
    'malformed command data restarts commands on the same connection',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      await flushMessages();
      peer.sendData('commands', utf8.encode('private data'));
      await flushMessages();
      expect(peer.closed, isFalse);
      expect(h.transports.single.closes, 0);
      expect(h.connectivity.snapshot.activePeers, hasLength(1));
      await h.clock.elapse(SyncDefaults.reconnectInterval);
      expect(
        peer.messages.whereType<CommandReplicationMessageDependency>(),
        hasLength(2),
      );
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(
        peer.messages.last,
        isA<CommandReplicationMessageCommandAdvanced>(),
      );
      _expectSafeLogs(h.logger);
    },
  );

  test(
    'persistent command failure retries at the configured interval',
    () async {
      final h = await _Harness.create(
        reconnectInterval: const Duration(seconds: 2),
      );
      h.store.readState = () async => throw Exception('private data');
      final peer = h.discover();
      await flushMessages();
      expect(h.store.stateReads, 1);
      await h.clock.elapse(const Duration(seconds: 1));
      expect(h.store.stateReads, 1);
      await h.clock.elapse(const Duration(seconds: 1));
      expect(h.store.stateReads, 2);
      expect(peer.closed, isFalse);
      expect(h.activeReplicationTimers, 1);
      await h.coordinator.close();
      await h.clock.elapse(const Duration(seconds: 4));
      expect(h.store.stateReads, 2);
      expect(h.clock.activeTimers, 0);
    },
  );

  test('connection closure cancels a pending command restart', () async {
    final h = await _Harness.create();
    final peer = h.discover();
    await flushMessages();
    peer.sendData('commands', utf8.encode('malformed command'));
    await flushMessages();
    expect(h.activeReplicationTimers, 1);
    await peer.channel.foreign.sink.close();
    await flushMessages();
    expect(h.activeReplicationTimers, 0);
    await h.clock.elapse(SyncDefaults.reconnectInterval);
    expect(h.clock.activeTimers, 0);
    expect(h.store.stateReads, 1);
    expect(h.connectivity.snapshot.activePeers, isEmpty);
  });

  test(
    'late command work cannot affect a restarted protocol session',
    () async {
      final h = await _Harness.create();
      final peer = h.discover();
      await flushMessages();
      final saving = Completer<void>();
      h.store.save = (_) => saving.future;
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      peer.sendSession(const SessionMessageClose('commands', 1));
      await flushMessages();
      await h.clock.elapse(SyncDefaults.reconnectInterval);
      expect(
        peer.messages.whereType<CommandReplicationMessageDependency>(),
        hasLength(2),
      );
      saving.completeError(Exception('late failure'));
      await flushMessages();
      expect(h.connectivity.snapshot.activePeers, hasLength(1));
      expect(h.connectivity.snapshot.lastFailure, isNull);
      expect(peer.closed, isFalse);
      h.store.save = null;
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(
        peer.messages.last,
        isA<CommandReplicationMessageCommandAdvanced>(),
      );
    },
  );

  test(
    'both coordinators resume command exchange after a write failure',
    () async {
      final first = await _Harness.create();
      final second = await _Harness.create(ownKey: 1);
      final pair = createMemoryPeerPair(first.identities.ownData.discoveryId);
      second.store.save = (_) async => throw Exception('write failed');
      await first.store.addStoredCommand(_command());
      second.transports.single.discovery.add(pair.first);
      first.transports.single.discovery.add(pair.second);
      await flushMessages();
      expect(
        second.connectivity.snapshot.lastFailure,
        'Sync command replication failed',
      );
      expect(await second.store.getStoredCommand(_command().commandId), isNull);
      second.store.save = null;
      await first.clock.elapse(SyncDefaults.reconnectInterval);
      await second.clock.elapse(SyncDefaults.reconnectInterval);
      expect(
        await second.store.getStoredCommand(_command().commandId),
        isNotNull,
      );
      final reverse = _command(actor: 'reverse');
      await second.store.addStoredCommand(reverse);
      await flushMessages();
      expect(await first.store.getStoredCommand(reverse.commandId), isNotNull);
      expect(first.connectivity.snapshot.activePeers, hasLength(1));
      expect(second.connectivity.snapshot.activePeers, hasLength(1));
      expect(first.transports.single.closes, 0);
      expect(second.transports.single.closes, 0);
    },
  );

  test('duplicate closes do not delay the command retry', () async {
    final h = await _Harness.create(
      reconnectInterval: const Duration(seconds: 2),
    );
    final peer = h.discover();
    await flushMessages();
    peer.sendSession(const SessionMessageClose('commands', 1));
    await flushMessages();
    await h.clock.elapse(const Duration(seconds: 1));
    peer.sendSession(const SessionMessageClose('commands', 1));
    await flushMessages();
    expect(h.activeReplicationTimers, 1);
    expect(h.store.stateReads, 1);
    await h.clock.elapse(const Duration(seconds: 1));
    expect(h.activeReplicationTimers, 0);
    expect(peer.numbers['commands'], 2);
    peer.send(CommandReplicationMessageCommand(_command()));
    await flushMessages();
    expect(peer.messages.last, isA<CommandReplicationMessageCommandAdvanced>());
  });

  for (final cause in [
    'peer replacement',
    'peer closure',
    'transport',
    'close',
  ]) {
    test('$cause cancels the command retry', () async {
      final h = await _Harness.create(
        reconnectInterval: const Duration(seconds: 2),
      );
      final peer = h.discover();
      await flushMessages();
      peer.sendData('commands', utf8.encode('private data'));
      await flushMessages();
      expect(h.activeReplicationTimers, 1);
      final retry = h.replicationCallbacks.last;
      switch (cause) {
        case 'peer replacement':
          await peer.channel.foreign.sink.close();
          h.discover();
        case 'peer closure':
          await peer.channel.foreign.sink.close();
        case 'transport':
          h.transports.single.discovery.addError(Exception('private data'));
        case 'close':
          await h.coordinator.close();
      }
      await flushMessages();
      retry();
      await h.clock.elapse(const Duration(seconds: 2));
      expect(h.store.stateReads, cause == 'peer replacement' ? 2 : 1);
      expect(h.activeReplicationTimers, 0);
      expect(peer.closed, isTrue);
    });
  }

  test('old replication completion cannot retire its replacement', () async {
    final h = await _Harness.create();
    final read = Completer<EventDatabaseState>();
    h.store.readState = () => read.future;
    final old = h.discover();
    await flushMessages();
    h.store.readState = null;
    expect(old.closed, isFalse);
    await old.channel.foreign.sink.close();
    final current = h.discover();
    await flushMessages();
    expect(old.closed, isTrue);
    expect(current.messages.single, isA<CommandReplicationMessageDependency>());
    read.completeError(StateError('private data'));
    await flushMessages();
    expect(current.closed, isFalse);
    await h.coordinator.close();
    await flushMessages();
    expect(current.closed, isTrue);
  });

  test('close during startup is prompt and closes a late startup', () async {
    final h = await _Harness.create(start: false);
    final starting = Completer<void>();
    h.onStart = () => starting.future;
    h.connectivity.start();
    await _closePromptly(h.connectivity);
    expect(h.transports.single.closes, 1);
    starting.complete();
    await flushMessages();
    expect(h.transports.single.closes, 2);
    expect(h.clock.activeTimers, 0);
  });

  test('close cancels the reconnect delay', () async {
    final h = await _Harness.create();
    h.transports.single.discovery.addError(Exception('disconnected'));
    await flushMessages();
    await _closePromptly(h.connectivity);
    await h.clock.elapse(const Duration(seconds: 20));
    expect(h.attempts, 1);
    expect(h.clock.activeTimers, 0);
  });

  test(
    'close during a blocked store write prevents late advancement',
    () async {
      final h = await _Harness.create();
      final save = Completer<void>();
      h.store.save = (_) => save.future;
      final peer = h.discover();
      await flushMessages();
      peer.send(CommandReplicationMessageCommand(_command()));
      await flushMessages();
      expect(h.store.saves, 1);
      await h.coordinator.close().timeout(const Duration(seconds: 1));
      await flushMessages();
      expect(peer.closed, isTrue);
      save.complete();
      await flushMessages();
      expect(peer.messages, hasLength(1));
    },
  );

  test('replacement proceeds while the old store write is blocked', () async {
    final h = await _Harness.create();
    final save = Completer<void>();
    h.store.save = (_) => save.future;
    final old = h.discover();
    await flushMessages();
    old.send(CommandReplicationMessageCommand(_command()));
    await flushMessages();
    expect(h.store.saves, 1);
    await old.channel.foreign.sink.close();
    final replacement = h.discover();
    await flushMessages();
    expect(old.closed, isTrue);
    expect(
      replacement.messages.single,
      isA<CommandReplicationMessageDependency>(),
    );
    save.complete();
    await flushMessages();
    expect(old.messages, hasLength(1));
    expect(replacement.closed, isFalse);
  });

  test('blocked peer cleanup does not delay shutdown', () async {
    final h = await _Harness.create();
    final cancelled = Completer<void>();
    var cancellationStarted = false;
    final incoming = StreamController<Uint8List>(
      onCancel: () {
        cancellationStarted = true;
        return cancelled.future;
      },
    );
    // An unlistened outgoing stream keeps sink.close() pending.
    final outgoing = StreamController<Uint8List>();
    h.transports.single.discovery.add(
      CandidateConnection(
        StreamChannel(incoming.stream, outgoing.sink),
        peerDiscoveryId: Uuid4.staticValue(1),
      ),
    );
    incoming.add(ascii.encode('OK'));
    await flushMessages();
    await h.coordinator.close().timeout(const Duration(seconds: 1));
    expect(cancellationStarted, isTrue);
    cancelled.completeError(StateError('private data'));
    await outgoing.stream.drain<void>();
    await incoming.close();
    await flushMessages();
    expect(
      h.logger.entries.any((entry) => entry.message == 'Sync cleanup failed'),
      isTrue,
    );
    _expectSafeLogs(h.logger);
  });

  test(
    'blocked cleanup does not delay close and late failures are observed',
    () async {
      final h = await _Harness.create();
      await flushMessages();
      final closing = Completer<void>();
      final cancelling = Completer<void>();
      h.transports.single.onClose = () => closing.future;
      h.transports.single.discovery.onCancel = () => cancelling.future;
      await _closePromptly(h.connectivity);
      closing.completeError(StateError('private data'));
      cancelling.completeError(Exception('private data'));
      await flushMessages();
      expect(
        h.logger.entries.where(
          (entry) => entry.message == 'Sync cleanup failed',
        ),
        hasLength(2),
      );
      _expectSafeLogs(h.logger);
    },
  );

  test('starting replication leaves connectivity idle', () async {
    final h = await _Harness.create(start: false);
    h.coordinator.start();
    await flushMessages();
    expect(h.attempts, 0);
    expect(h.connectivity.snapshot.connection, ConnectionState.idle);
  });

  test('closing replication leaves transport recovery running', () async {
    final h = await _Harness.create();
    await flushMessages();
    await h.coordinator.close();
    expect(h.transports.single.closes, 0);
    expect(h.connectivity.snapshot.connection, ConnectionState.connected);
    h.transports.single.discovery.addError(Exception('offline'));
    await flushMessages();
    await h.clock.elapse(h.connectivity.reconnectInterval);
    expect(h.attempts, 2);
    expect(h.connectivity.snapshot.connection, ConnectionState.connected);
    expect(h.transports.last.ownId, isNull);
  });

  test('consumer cancellation disables discovery and releases peers', () async {
    final h = await _Harness.create();
    final admitted = h.discover();
    final pending = h.incoming();
    await flushMessages();
    await h.coordinator.close();
    await pending.sink.done;
    final latePeer = h.discover();
    await flushMessages();
    expect(h.transports.single.ownId, isNull);
    expect(h.connectivity.snapshot.activePeers, isEmpty);
    expect(admitted.closed, isTrue);
    expect(latePeer.closed, isTrue);
    expect(latePeer.starts, isEmpty);
  });

  test('repeated coordinator closure leaves injected stores usable', () async {
    final h = await _Harness.create();
    await flushMessages();
    await h.coordinator.close();
    await h.coordinator.close();
    expect(h.transports.single.closes, 0);
    expect(h.identities.activePeers, hasLength(2));
    await h.store.addStoredCommand(_command());
  });

  test('repeated connectivity closure closes the transport once', () async {
    final h = await _Harness.create();
    await flushMessages();
    await h.connectivity.close();
    await h.connectivity.close();
    expect(h.transports.single.closes, 1);
  });

  test('repeated connectivity startup throws', () async {
    final h = await _Harness.create();
    expect(h.connectivity.start, throwsStateError);
    expect(h.attempts, 1);
  });

  test('connectivity startup after closure throws', () async {
    final h = await _Harness.create(start: false);
    await h.connectivity.close();
    expect(h.connectivity.start, throwsStateError);
    expect(h.attempts, 0);
  });

  test('repeated coordinator startup throws', () async {
    final h = await _Harness.create();
    expect(h.coordinator.start, throwsStateError);
  });

  test('coordinator startup after closure throws', () async {
    final h = await _Harness.create(start: false);
    await h.coordinator.close();
    expect(h.coordinator.start, throwsStateError);
    expect(h.attempts, 0);
  });
}

class _Harness {
  final store = _Store();
  final Peering identities;
  final logger = RecordingLogger();
  final clock = TestClock();
  final transports = <_Transport>[];
  final callbacks = <void Function()>[];
  final replicationCallbacks = <void Function()>[];
  final replicationTimers = <Timer>[];
  int get activeReplicationTimers =>
      replicationTimers.where((t) => t.isActive).length;
  Future<void> Function()? onStart;
  Object? factoryFailure;
  int attempts = 0;
  late final SyncCoordinator coordinator;
  late final Connectivity connectivity;

  _Harness._(
    this.identities, {
    Duration? reconnectInterval,
    BlobStore? blobStore,
  }) {
    connectivity = Connectivity(
      peering: identities,
      logger: logger,
      timeProvider: clock,
      timerFactory: (delay, callback) {
        callbacks.add(callback);
        return clock.schedule(delay, callback);
      },
      reconnectInterval: reconnectInterval ?? SyncDefaults.reconnectInterval,
      createTransport: () {
        attempts++;
        if (factoryFailure != null) throw factoryFailure!;
        final transport = _Transport()..onStart = onStart;
        transports.add(transport);
        return transport;
      },
    );
    coordinator = SyncCoordinator(
      connectivity: connectivity,
      eventStore: store,
      blobStore: blobStore,
      logger: logger,
      timerFactory: (delay, callback) {
        replicationCallbacks.add(callback);
        final timer = clock.schedule(delay, callback);
        replicationTimers.add(timer);
        return timer;
      },
      reconnectInterval: connectivity.reconnectInterval,
    );
    addTearDown(connectivity.close);
    addTearDown(coordinator.close);
  }

  static Future<_Harness> create({
    bool start = true,
    int ownKey = 0,
    Duration? reconnectInterval,
    BlobStore? blobStore,
  }) async {
    final harness = _Harness._(
      await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(ownKey),
        Uuid4.staticValue(ownKey),
      ),
      reconnectInterval: reconnectInterval,
      blobStore: blobStore,
    );
    await harness.identities.changeName('Device');
    for (final value in [0, 1, 2]) {
      if (value == ownKey) continue;
      await harness.identities.mergeReplicationData(
        (await Peering.create(
          MemoryPeeringStore(),
          PublicKey.staticValue(value),
          Uuid4.staticValue(value),
        )).getReplicationData(),
      );
    }
    if (start) {
      harness.coordinator.start();
      harness.connectivity.start();
    }
    return harness;
  }

  StreamChannel<Uint8List> incoming() {
    final pair = createMemoryPeerPair(identities.ownData.discoveryId);
    transports.last.discovery.add(pair.second);
    return pair.first.channel;
  }

  StreamChannel<Uint8List> outgoing() {
    final pair = createMemoryPeerPair(Uuid4.staticValue(1));
    transports.last.discovery.add(pair.first);
    return pair.second.channel;
  }

  _Peer discover({Uuid4? id, String? ignore}) {
    final peer = _Peer(ignore: ignore);
    transports.last.discovery.add(
      CandidateConnection(
        peer.channel.local,
        peerDiscoveryId: id ?? Uuid4.staticValue(1),
      ),
    );
    return peer;
  }
}

class _Transport implements Transport {
  Future<void>? discoveryDelay;
  Uuid4? ownId;
  Set<Uuid4> allowed = {};
  final discovery = StreamController<CandidateConnection>();
  Future<void> Function()? onStart;
  Future<void> Function()? onClose;
  int starts = 0;
  int closes = 0;

  @override
  Stream<CandidateConnection> get candidateConnections => discovery.stream;

  @override
  Future<void> get done => discovery.done;

  @override
  Future<void> enableDiscovery(
    Uuid4 ownDiscoveryId,
    Set<Uuid4> peerDiscoveryIds,
  ) async {
    ownId = ownDiscoveryId;
    allowed = Set.unmodifiable(peerDiscoveryIds);
    if (discoveryDelay case final delay?) await delay;
  }

  @override
  Future<void> disableDiscovery() async {
    ownId = null;
    allowed = {};
  }

  @override
  Future<void> start() {
    expect(discovery.hasListener, isTrue);
    starts++;
    return onStart?.call() ?? Future<void>.value();
  }

  @override
  Future<void> close() {
    closes++;
    return onClose?.call() ?? discovery.close();
  }
}

class _Peer {
  static final _commandCodec = CommandReplicationMessageCodec();
  static final _blobCodec = BlobReplicationMessageCodec();

  final peeringMessages = <PeeringReplicationMessage>[];
  final blobMessages = <BlobReplicationMessage>[];
  final numbers = <String, int>{};
  final starts = <SessionMessageStart>[];
  final acks = <SessionMessageStartAck>[];
  final closes = <SessionMessageClose>[];
  final channel = StreamChannelController<Uint8List>();
  final messages = <CommandReplicationMessage>[];
  bool closed = false;

  void sendSession(SessionMessage message) =>
      channel.foreign.sink.add(SessionMessage.codec.toBinary(message));

  _Peer({String? ignore}) {
    var handshake = true;
    channel.foreign.stream.listen((bytes) {
      if (handshake) {
        handshake = false;
        channel.foreign.sink.add(ascii.encode('OK'));
        return;
      }
      final message = SessionMessage.codec.fromBinary(bytes);
      final protocol = message.protocol;
      switch (message) {
        case SessionMessageStart(:final number):
          starts.add(message);
          numbers[protocol] = number;
          if (protocol != ignore) {
            sendSession(SessionMessageStartAck(protocol, number));
          }
        case SessionMessageData(:final number, :final data):
          expect(number, numbers[protocol]);
          switch (protocol) {
            case 'commands':
              messages.add(_commandCodec.fromBinary(data));
            case 'blobs':
              blobMessages.add(_blobCodec.fromBinary(data));
            case 'peering':
              peeringMessages.add(
                PeeringReplicationMessageCodec().fromBinary(data),
              );
            default:
              fail('Unexpected protocol: $protocol');
          }
        case SessionMessageClose():
          closes.add(message);
        case SessionMessageStartAck():
          acks.add(message);
      }
    });
    unawaited(channel.foreign.sink.done.then((_) => closed = true));
    addTearDown(channel.foreign.sink.close);
  }

  void start(String protocol, int number) {
    numbers[protocol] = number;
    sendSession(SessionMessageStart(protocol, number));
  }

  void sendData(String protocol, Uint8List data) =>
      sendSession(SessionMessageData(protocol, numbers[protocol]!, data));

  void send(CommandReplicationMessage message) =>
      sendData('commands', _commandCodec.toBinary(message));

  void sendBlob(BlobReplicationMessage message) =>
      sendData('blobs', _blobCodec.toBinary(message));

  void sendPeering(PeeringReplicationMessage message) =>
      sendData('peering', PeeringReplicationMessageCodec().toBinary(message));
}

class _Store extends MemoryEventStore {
  Future<EventDatabaseState> Function()? readState;
  Future<void> Function(StoredCommand)? save;
  int stateReads = 0;
  int saves = 0;

  @override
  Future<EventDatabaseState> getState() {
    stateReads++;
    return readState?.call() ?? super.getState();
  }

  @override
  Future<void> addStoredCommand(StoredCommand command) {
    saves++;
    return save?.call(command) ?? super.addStoredCommand(command);
  }
}

StoredCommand _command({String actor = 'writer'}) => StoredCommand(
  blobs: const [],
  commandId: CommandId(actor, 1),
  dependency: CommandDependency(),
  occuredAt: DateTime.utc(2026),
  events: [
    StoredCommandEvent(
      streamPath: 'test',
      encodedEvent: EncodedEvent(kind: 'test', bytes: Uint8List.fromList([1])),
      occuredAt: DateTime.utc(2026),
    ),
  ],
);

Future<void> _closePromptly(Connectivity connectivity) =>
    connectivity.close().timeout(const Duration(seconds: 1));

void _expectSafeLogs(RecordingLogger logger) {
  expect(logger.entries, isNotEmpty);
  for (final entry in logger.entries) {
    expect(entry.message, isNot(contains('private data')));
    expect(entry.error, isNull);
    expect(entry.stackTrace.toString(), isNot(contains('private data')));
  }
}
