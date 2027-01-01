import 'dart:async';
import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:test/test.dart';
import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';

void main() {
  final ids = [for (var i = 0; i < 3; i++) Uuid4.staticValue(i)];
  test('cancellation releases both endpoints until renewed interest', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'first');
    final second = network.createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final local = <CandidateConnection>[];
    final remote = <CandidateConnection>[];
    first.candidateConnections.listen(local.add);
    second.candidateConnections.listen(remote.add);
    await Future.wait([first.start(), second.start()]);
    await first.enableDiscovery(ids[0], {ids[1]});
    await second.enableDiscovery(ids[1], {});
    await _flush();
    expect(local.single.peerDiscoveryId, ids[1]);
    expect(remote.single.isInitiator, isFalse);
    await local.single.channel.stream.listen(null).cancel();
    await remote.single.channel.sink.done;
    await first.enableDiscovery(ids[0], {ids[1], ids[2]});
    await _flush();
    expect(local, hasLength(1));
    await first.disableDiscovery();
    await first.enableDiscovery(ids[0], {ids[1]});
    await _flush();
    expect(local, hasLength(2));
    expect(remote, hasLength(2));
  });

  test('mutating the supplied filter does not change discovery', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'first');
    final second = network.createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final outgoing = first.candidateConnections.first;
    await Future.wait([first.start(), second.start()]);
    final filter = {ids[1]};
    await first.enableDiscovery(ids[0], filter);
    filter.clear();

    await second.enableDiscovery(ids[1], {});
    expect((await outgoing).peerDiscoveryId, ids[1]);
  });

  test('transports discover each other and exchange messages', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'first');
    final second = network.createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final firstPeers = <CandidateConnection>[];
    final secondPeers = <CandidateConnection>[];
    first.candidateConnections.listen(firstPeers.add);
    second.candidateConnections.listen(secondPeers.add);

    await Future.wait([first.start(), second.start()]);
    await Future.wait([
      first.enableDiscovery(ids[0], {ids[1]}),
      second.enableDiscovery(ids[1], {ids[0]}),
    ]);
    await _flush();

    final received = <Uint8List>[];
    secondPeers.single.channel.stream.listen(received.add);
    firstPeers.single.channel.sink.add(Uint8List.fromList([1]));
    firstPeers.single.channel.sink.add(Uint8List.fromList([255]));
    await _flush();
    expect(received, [
      [1],
      [255],
    ]);
  });

  test('a late subscriber receives records sent before peer closure', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'first');
    final second = network.createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final firstPeer = first.candidateConnections.first;
    final secondPeer = second.candidateConnections.first;
    await Future.wait([first.start(), second.start()]);
    await first.enableDiscovery(ids[0], {ids[1]});
    await second.enableDiscovery(ids[1], {ids[0]});
    final sender = (await firstPeer).channel;
    final receiver = (await secondPeer).channel;

    sender.sink.add(Uint8List.fromList([42]));
    await sender.sink.close();
    await receiver.sink.done;

    expect(await receiver.stream.toList(), [
      [42],
    ]);
  });

  test('a new transport discovers every active peer once', () async {
    final network = MemoryTransportNetwork();
    final transports = [
      network.createTransport(actor: 'a'),
      network.createTransport(actor: 'b'),
      network.createTransport(actor: 'c'),
    ];
    addTearDown(() async {
      await Future.wait(transports.map((transport) => transport.close()));
    });
    final discovered = <String, List<CandidateConnection>>{
      for (final transport in transports) transport.actor: [],
    };
    final filter = ids.toSet();
    for (final (index, transport) in transports.indexed) {
      transport.candidateConnections.listen(discovered[transport.actor]!.add);
      await transport.start();
      await transport.enableDiscovery(ids[index], filter);
    }
    await _flush();

    expect(discovered.values, everyElement(hasLength(2)));
  });

  test('separate networks do not discover each other', () async {
    final first = MemoryTransportNetwork().createTransport(actor: 'first');
    final second = MemoryTransportNetwork().createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final firstPeers = <CandidateConnection>[];
    final secondPeers = <CandidateConnection>[];
    first.candidateConnections.listen(firstPeers.add);
    second.candidateConnections.listen(secondPeers.add);

    await Future.wait([first.start(), second.start()]);
    await Future.wait([
      first.enableDiscovery(ids[0], {ids[1]}),
      second.enableDiscovery(ids[1], {ids[0]}),
    ]);
    await _flush();

    expect(firstPeers, isEmpty);
    expect(secondPeers, isEmpty);
  });

  test('closing a transport closes both peer endpoints', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'first');
    final second = network.createTransport(actor: 'second');
    addTearDown(() async => Future.wait([first.close(), second.close()]));
    final firstPeer = first.candidateConnections.first;
    final secondPeer = second.candidateConnections.first;
    await Future.wait([first.start(), second.start()]);
    await Future.wait([
      first.enableDiscovery(ids[0], {ids[1]}),
      second.enableDiscovery(ids[1], {ids[0]}),
    ]);
    final firstEndpoint = await firstPeer;
    final secondEndpoint = await secondPeer;
    final firstDone = firstEndpoint.channel.stream.drain<void>();
    final secondDone = secondEndpoint.channel.stream.drain<void>();

    await first.close();

    await Future.wait([firstDone, secondDone]);
  });

  test('actor can be reused after its transport closes', () async {
    final network = MemoryTransportNetwork();
    final first = network.createTransport(actor: 'actor');
    final duplicate = network.createTransport(actor: 'actor');
    await first.start();
    await expectLater(duplicate.start(), throwsStateError);
    await first.close();
    final replacement = network.createTransport(actor: 'actor');

    await replacement.start();

    await Future.wait([duplicate.close(), replacement.close()]);
  });

  for (final actor in ['', ' \t\n ']) {
    test('blank actor is rejected', () {
      expect(
        () => MemoryTransportNetwork().createTransport(actor: actor),
        throwsArgumentError,
      );
    });
  }

  test('start is single-use and close is idempotent', () async {
    final transport = MemoryTransportNetwork().createTransport(actor: 'actor');
    await transport.start();

    await expectLater(transport.start(), throwsStateError);
    await Future.wait([transport.close(), transport.close()]);
    await transport.close();
    await expectLater(transport.start(), throwsStateError);
  });
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);
