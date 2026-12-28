import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'proxy_transport_test_helper.dart';

void main() {
  const interval = ProxyTransport.defaultDiscoveryInterval;
  late TestProxy proxy;
  late TestClock clock;
  late TestTransport a;
  late TestTransport b;

  setUp(() {
    proxy = TestProxy();
    clock = TestClock();
    a = TestTransport(proxy, clock, 'a');
    b = TestTransport(proxy, clock, 'b');
  });

  tearDown(() async {
    await Future.wait([a.close(), b.close()]);
    expect(clock.activeTimers, 0);
  });

  Future<void> connect() async {
    await Future.wait([a.start(), b.start()]);
    await flushMessages();
    expect(a.peers, hasLength(1));
    expect(b.peers, hasLength(1));
  }

  test(
    'discovery is initially off and enabling it twice starts one timer',
    () async {
      await a.transport.start();
      await b.start();
      await clock.elapse(interval);
      expect(a.peers, isEmpty);
      expect(b.peers, isEmpty);
      await a.enable();
      await a.enable();
      await flushMessages();
      expect(a.peers, hasLength(1));
      expect(clock.activeTimers, 2);
    },
  );

  test(
    'simultaneous discovery creates one connection across repeated broadcasts',
    () async {
      await connect();
      await clock.elapse(interval * 3);
      expect(a.peers, hasLength(1));
      expect(b.peers, hasLength(1));
    },
  );

  for (final first in ['a', 'b']) {
    test('both endpoints open immediately when $first starts first', () async {
      await (first == 'a' ? a : b).start();
      await flushMessages();
      await (first == 'a' ? b : a).start();
      await flushMessages();
      expect(a.peers, hasLength(1));
      expect(b.peers, hasLength(1));
    });
  }

  for (final actor in ['a', 'b']) {
    test('reconnecting $actor replaces only the old socket', () async {
      await connect();
      final previous = actor == 'a' ? a : b;
      final survivor = actor == 'a' ? b : a;
      final stale = proxy.sockets[actor]!;
      final old = survivor.peers.single.channel;
      await previous.close();
      final replacement = TestTransport(proxy, clock, actor);
      addTearDown(replacement.close);
      await replacement.start();
      await flushMessages();
      expect(survivor.peers, hasLength(2));
      await old.sink.done;
      final channel = survivor.peers.last.channel;
      expect(survivor.peers.last.discoveryId, device(actor));
      final id = proxy.sent.whereType<ProxyMessageConnect>().last.connectionId;
      for (final message in [
        ProxyMessageData(
          socketId: stale,
          connectionId: id,
          data: base64Encode([0]),
        ),
        ProxyMessageDisconnect(socketId: stale, connectionId: id),
      ]) {
        proxy.injectRaw(survivor.actor, jsonEncode(message.toJson()));
      }
      replacement.peers.single.channel.sink.add(Uint8List.fromList([1]));
      expect(await channel.stream.first, [1]);
    });
  }

  test(
    'a connection from an undiscovered socket cannot replace a channel',
    () async {
      await connect();
      proxy.injectRaw(
        'b',
        jsonEncode(
          const ProxyMessageConnect(socketId: 999, connectionId: 2).toJson(),
        ),
      );
      a.peers.single.channel.sink.add(Uint8List.fromList([7]));
      expect(await b.peers.single.channel.stream.first, [7]);
      expect(b.peers, hasLength(1));
    },
  );

  test('adding a discovery ID enables dialing without restarting', () async {
    await a.transport.start();
    await a.transport.enableDiscovery(device('a'), []);
    await b.start();
    await clock.elapse(interval);
    expect(a.peers, isEmpty);
    expect(b.peers, isEmpty);
    await a.enable();
    await flushMessages();
    expect(a.peers.single.discoveryId, device('b'));
    expect(b.peers.single.discoveryId, device('a'));
  });

  test('ignores its own discovery and isolates groups', () async {
    final other = TestTransport(proxy, clock, 'c', group: 'other');
    await a.start();
    await other.start();
    await clock.elapse(interval * 2);
    expect(a.peers, isEmpty);
    expect(other.peers, isEmpty);
    await other.close();
  });

  test(
    'disabling discovery preserves existing channels and blocks new ones',
    () async {
      await connect();
      await a.transport.disableDiscovery();
      await a.transport.disableDiscovery();
      final c = TestTransport(proxy, clock, 'c');
      await c.start();
      await clock.elapse(interval);
      expect(a.peers, hasLength(1));
      expect(c.peers, hasLength(1));
      b.peers.first.channel.sink.add(utf8.encode('still connected'));
      expect(
        await a.peers.single.channel.stream.map(utf8.decode).first,
        'still connected',
      );
      await c.close();
    },
  );

  test(
    'buffers immediate data and preserves order for a late listener',
    () async {
      final payloads = [
        Uint8List.fromList([0, 255]),
        Uint8List(0),
        Uint8List.fromList([128]),
      ];
      a.onPeer = (peer) => payloads.forEach(peer.channel.sink.add);
      await connect();
      final received = <Uint8List>[];
      b.peers.single.channel.stream.listen(received.add);
      await flushMessages();
      expect(received, payloads);
    },
  );

  test(
    'closing one peer leaves the others connected in both directions',
    () async {
      await connect();
      final c = TestTransport(proxy, clock, 'c');
      c.onPeer = (peer) {
        peer.channel.stream.listen((data) => peer.channel.sink.add(data));
      };
      await c.start();
      await flushMessages();
      await a.peers.first.channel.sink.close();
      await flushMessages();
      for (final endpoint in [a, b]) {
        final channel = endpoint.peers.last.channel;
        channel.sink.add(utf8.encode('ping'));
        expect(await channel.stream.map(utf8.decode).first, 'ping');
      }
      expect(proxy.connections, hasLength(3));
      await c.close();
    },
  );

  for (final closure in ['sink', 'subscription']) {
    test('$closure closure disconnects both ends without an echo', () async {
      await connect();
      final left = a.peers.single.channel;
      final right = b.peers.single.channel;
      if (closure == 'sink') {
        await left.sink.close();
      } else {
        await left.stream.listen((_) {}).cancel();
      }
      await flushMessages();
      await Future.wait([left.sink.done, right.sink.done]);
      expect(await right.stream.toList(), isEmpty);
      expect(
        proxy.sent.whereType<ProxyMessageDisconnect>().single.socketId,
        proxy.sockets['b'],
      );
      await clock.elapse(interval);
      expect(a.peers, hasLength(2));
      expect(b.peers, hasLength(2));
    });
  }

  test('each initiator numbers retries independently per socket', () async {
    await connect();
    final c = TestTransport(proxy, clock, 'c');
    addTearDown(c.close);
    await c.start();
    await flushMessages();
    await a.peers.first.channel.sink.close();
    await flushMessages();
    await clock.elapse(interval);

    final connects = proxy.sent.whereType<ProxyMessageConnect>();
    Iterable<int> idsTo(String remote) => connects
        .where((message) => message.socketId == proxy.sockets[remote])
        .map((message) => message.connectionId);
    // a opens b, then c, then b again. b opens its first connection to c.
    expect(idsTo('b'), [1, 2]);
    expect(idsTo('c'), [1, 1]);
  });

  test('late connection messages cannot affect a replacement', () async {
    await connect();
    final old = a.peers.single.channel;
    old.sink.add(utf8.encode('old'));
    await old.sink.close();
    await flushMessages();
    final stale = proxy.sent
        .where(
          (m) =>
              m is ProxyMessageConnect ||
              m is ProxyMessageData ||
              m is ProxyMessageDisconnect,
        )
        .toList();
    await clock.elapse(interval);
    for (final message in stale) {
      proxy.injectRaw(
        'b',
        jsonEncode(message.toJson(senderSocket: proxy.sockets['a'])),
      );
    }
    a.peers.last.channel.sink.add(utf8.encode('new'));
    expect(await b.peers.last.channel.stream.map(utf8.decode).first, 'new');
  });

  for (final failure in [false, true]) {
    test(
      'socket ${failure ? 'failure' : 'closure'} ends discovery and peers',
      () async {
        await connect();
        if (failure) {
          proxy.connections['a']!.sink.addError(
            const FormatException('socket failed'),
          );
        } else {
          unawaited(proxy.connections['a']!.sink.close());
        }
        await a.finished.future;
        await a.peers.single.channel.sink.done;
        expect(a.errors, failure ? [isA<FormatException>()] : isEmpty);
        expect(proxy.sent.whereType<ProxyMessageDisconnect>(), isEmpty);
        await expectLater(a.start(), throwsStateError);
      },
    );
  }

  test('startup failure is reported by start only', () async {
    await a.close();
    a = TestTransport(
      proxy,
      clock,
      'a',
      open: (_, _) async {
        throw const FormatException('opening failed');
      },
    );
    await expectLater(a.start(), throwsFormatException);
    await a.finished.future;
    expect(a.errors, isEmpty);
  });

  test('close during startup disposes a late connection', () async {
    await a.close();
    final opening = Completer<StreamChannel<Object?>>();
    a = TestTransport(proxy, clock, 'a', open: (_, _) => opening.future);
    final starting = a.transport.start();
    await a.close();
    opening.complete(
      await proxy.open(
        'ws://unused',
        const ProxyInit(group: 'test').toHeaders(),
      ),
    );
    await starting;
    await flushMessages();
    expect(proxy.connections, isEmpty);
    expect(proxy.sent, isEmpty);
  });

  test('start once and idempotent close', () async {
    await a.start();
    await expectLater(a.start(), throwsStateError);
    await Future.wait([a.close(), a.close()]);
    await a.close();
    await expectLater(a.start(), throwsStateError);
  });

  test('closing a peer cancels an in-progress outgoing stream', () async {
    await connect();
    final source = StreamController<Uint8List>();
    final received = <Uint8List>[];
    b.peers.single.channel.stream.listen(received.add);
    final adding = a.peers.single.channel.sink.addStream(source.stream);
    source.add(Uint8List.fromList([255]));
    await flushMessages();
    expect(received, [
      [255],
    ]);
    await a.peers.single.channel.sink.close();
    await adding;
    expect(source.hasListener, isFalse);
    await source.close();
  });

  test(
    'local sink errors close the channel and surface through sink.done',
    () async {
      await connect();
      final sink = a.peers.single.channel.sink;
      final failure = expectLater(sink.done, throwsFormatException);
      sink.addError(const FormatException('local failure'));
      await failure;
      await flushMessages();
      await b.peers.single.channel.sink.done;
      expect(a.errors, isEmpty);
    },
  );

  test('malformed message diagnostics exclude payload contents', () async {
    await a.close();
    final logger = RecordingLogger();
    a = TestTransport(proxy, clock, 'a', logger: logger);
    await connect();
    proxy.injectRaw('a', 'secret-malformed-payload');
    await flushMessages();
    final warnings = logger.entries.where(
      (entry) => entry.level == LogLevel.warning,
    );
    expect(warnings, hasLength(1));
    expect(warnings.single.message, isNot(contains('secret')));
    expect(warnings.single.error, isNull);
  });

  test('close completes even when discovery has no listener', () async {
    final transport = ProxyTransport(
      config: ProxyTransportConfig(url: 'ws://unused', group: 'test'),
      logger: const NoopLogger(),
      openConnection: proxy.open,
      timerFactory: clock.schedule,
    );
    await transport.start();
    await transport.close();
    await transport.done;
    expect(await transport.candidateConnections.toList(), isEmpty);
  });
}
