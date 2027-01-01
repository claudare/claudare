import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'proxy_transport_test_helper.dart';

void main() {
  const interval = Duration(seconds: 1);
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
    'discovery is initially off and enabling it twice publishes once',
    () async {
      await a.transport.start();
      await b.start(dial: false);
      await clock.elapse(interval);
      expect(a.peers, isEmpty);
      expect(b.peers, isEmpty);
      await a.enable();
      await a.enable();
      await flushMessages();
      expect(a.peers, hasLength(1));
      expect(proxy.sent.whereType<ProxyClientMessageDiscovery>(), hasLength(2));
    },
  );

  test('crossed resets establish one channel without extra replies', () async {
    await connect();
    expect(proxy.direct, [
      DirectMessageReset.request,
      DirectMessageReset.request,
    ]);
    expect(a.peers.single.peerDiscoveryId, device('b'));
    expect(b.peers.single.isInitiator, isFalse);
    a.peers.single.channel.sink.add(utf8.encode('a to b'));
    b.peers.single.channel.sink.add(utf8.encode('b to a'));
    expect(
      await b.peers.single.channel.stream.map(utf8.decode).first,
      'a to b',
    );
    expect(
      await a.peers.single.channel.stream.map(utf8.decode).first,
      'b to a',
    );
  });

  for (final first in ['a', 'b']) {
    test('both endpoints open immediately when $first starts first', () async {
      await (first == 'a' ? a : b).start();
      await flushMessages();
      await (first == 'a' ? b : a).start();
      await flushMessages();
      expect(a.peers.single.peerDiscoveryId, device('b'));
      expect(b.peers.single.isInitiator, isFalse);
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
      await replacement.start(dial: actor == 'a');
      await flushMessages();
      expect(survivor.peers, hasLength(2));
      await old.sink.done;
      final channel = survivor.peers.last.channel;
      expect(
        survivor.peers.last.isInitiator,
        !replacement.peers.single.isInitiator,
      );
      proxy.injectRaw(
        survivor.actor,
        ProxyServerMessage.codec.toBinary(
          ProxyServerMessageDirect(
            socketId: stale,
            data: DirectMessage.codec.toBinary(
              DirectMessageData(data: Uint8List(1)),
            ),
          ),
        ),
      );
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
        ProxyServerMessage.codec.toBinary(
          ProxyServerMessageDirect(
            socketId: 999,
            data: DirectMessage.codec.toBinary(
              DirectMessageData(data: Uint8List(1)),
            ),
          ),
        ),
      );
      a.peers.single.channel.sink.add(Uint8List.fromList([7]));
      expect(await b.peers.single.channel.stream.first, [7]);
      expect(b.peers, hasLength(1));
    },
  );

  test('a repeated advertisement cannot reopen a released candidate', () async {
    await connect();
    await a.peers.single.channel.sink.close();
    proxy.injectRaw(
      'a',
      ProxyServerMessage.codec.toBinary(
        ProxyServerMessageDiscovery(
          socketId: proxy.sockets['b']!,
          discoveryId: device('b'),
        ),
      ),
    );
    await a.enable();
    await flushMessages();
    expect(a.peers, hasLength(1));
    expect(b.peers, hasLength(1));
  });

  test('incoming connections require no matching dial filter', () async {
    await a.transport.start();
    await a.transport.enableDiscovery(device('a'), {});
    await b.start();
    await flushMessages();
    expect(a.peers.single.isInitiator, isFalse);
    expect(b.peers.single.peerDiscoveryId, device('a'));
    expect(proxy.direct, [
      DirectMessageReset.request,
      DirectMessageReset.reply,
    ]);
  });

  test('mutating the supplied filter does not change discovery', () async {
    final filter = {device('b')};
    await a.transport.start();
    await a.transport.enableDiscovery(device('a'), filter);
    filter.clear();

    await b.start(dial: false);
    await flushMessages();
    expect(a.peers.single.peerDiscoveryId, device('b'));
  });

  test('adding a discovery ID enables dialing without restarting', () async {
    await a.transport.start();
    await a.transport.enableDiscovery(device('a'), {});
    await b.transport.start();
    await b.transport.enableDiscovery(device('b'), {});
    await flushMessages();
    expect(a.peers, isEmpty);
    expect(b.peers, isEmpty);
    await a.enable();
    await flushMessages();
    expect(proxy.direct, [
      DirectMessageReset.request,
      DirectMessageReset.reply,
    ]);
    expect(a.peers.single.peerDiscoveryId, device('b'));
    expect(b.peers.single.isInitiator, isFalse);
  });

  void inject(ProxyServerMessage message) =>
      proxy.injectRaw('a', ProxyServerMessage.codec.toBinary(message));

  void direct(DirectMessage message) => inject(
    ProxyServerMessageDirect(
      socketId: 99,
      data: DirectMessage.codec.toBinary(message),
    ),
  );

  test('an incoming reset needs no prior advertisement', () async {
    await a.start();
    direct(DirectMessageReset.request);
    await flushMessages();
    expect(a.peers.single.isInitiator, isFalse);
    expect(proxy.direct.single, DirectMessageReset.reply);
    expect(
      proxy.sent.whereType<ProxyClientMessageDirect>().single.socketId,
      99,
    );
  });

  test(
    'withdrawal during a reset leaves both peers ready for rediscovery',
    () async {
      await Future.wait([a.start(dial: false), b.start(dial: false)]);
      await flushMessages();
      await Future.wait([a.enable(), b.transport.disableDiscovery()]);
      await flushMessages();
      expect(a.peers, isEmpty);
      expect(b.peers, isEmpty);
      expect(proxy.direct, [
        DirectMessageReset.request,
        DirectMessageReset.reply,
      ]);

      await b.transport.enableDiscovery(device('b'), {});
      await flushMessages();
      expect(a.peers.single.peerDiscoveryId, device('b'));
      expect(b.peers.single.isInitiator, isFalse);
    },
  );

  Future<void> startReset() async {
    await a.start();
    inject(ProxyServerMessageDiscovery(socketId: 99, discoveryId: device('b')));
    await flushMessages();
    expect(proxy.direct.single, DirectMessageReset.request);
  }

  test(
    'a late reset completes once while the proxy socket stays healthy',
    () async {
      await startReset();
      for (var i = 0; i < 3; i++) {
        await clock.elapse(const Duration(seconds: 10));
        inject(const ProxyServerMessageKeepalive());
        await flushMessages();
      }
      expect(a.peers, isEmpty);
      expect(proxy.direct.single, DirectMessageReset.request);
      direct(DirectMessageReset.reply);
      await flushMessages();
      expect(a.peers.single.peerDiscoveryId, device('b'));
    },
  );

  test('an unexpected reply leaves the current channel open', () async {
    await startReset();
    direct(DirectMessageReset.reply);
    direct(DirectMessageReset.reply);
    direct(DirectMessageData(data: Uint8List.fromList([42])));
    await flushMessages();
    expect(await a.peers.single.channel.stream.first, [42]);
  });

  test('the peer reset separates delayed records from fresh ones', () async {
    await startReset();
    direct(DirectMessageReset.reply);
    await flushMessages();
    await a.peers.single.channel.sink.close();
    await a.transport.enableDiscovery(device('a'), {});
    await a.enable();
    direct(DirectMessageData(data: Uint8List(0)));
    direct(const DirectMessageClose());
    direct(DirectMessageReset.reply);
    direct(DirectMessageData(data: Uint8List.fromList([7])));
    await flushMessages();
    expect(a.peers, hasLength(2));
    expect(await a.peers.last.channel.stream.first, [7]);
  });

  test(
    'a reset replaces an active channel before delivering new data',
    () async {
      await startReset();
      direct(DirectMessageReset.reply);
      await flushMessages();
      final old = a.peers.single.channel;
      direct(DirectMessageReset.request);
      direct(DirectMessageData(data: Uint8List.fromList([42])));
      await old.sink.done;
      await flushMessages();
      expect(await old.stream.toList(), isEmpty);
      expect(a.peers, hasLength(2));
      expect(a.peers.last.isInitiator, isFalse);
      expect(await a.peers.last.channel.stream.first, [42]);
    },
  );

  test(
    'changes to the dial filter coalesce while waiting for a reset',
    () async {
      await startReset();
      await a.transport.enableDiscovery(device('a'), {});
      await a.enable();
      await flushMessages();
      expect(proxy.direct.single, DirectMessageReset.request);
      expect(a.peers, isEmpty);
      direct(DirectMessageReset.reply);
      await flushMessages();
      expect(a.peers.single.peerDiscoveryId, device('b'));
    },
  );

  test('a removed target is closed when the reset completes', () async {
    await startReset();
    await a.transport.enableDiscovery(device('a'), {});
    direct(DirectMessageReset.reply);
    await flushMessages();
    expect(proxy.direct.last, isA<DirectMessageClose>());
    expect(a.peers, isEmpty);
  });

  test(
    'disabling discovery during a reset closes the remote candidate',
    () async {
      await Future.wait([a.start(dial: false), b.start(dial: false)]);
      await flushMessages();
      await a.enable();
      await a.transport.disableDiscovery();
      await flushMessages();
      expect(a.peers, isEmpty);
      await b.peers.single.channel.sink.done;
      expect(proxy.direct, [
        DirectMessageReset.request,
        DirectMessageReset.reply,
        isA<DirectMessageClose>(),
      ]);
    },
  );

  test(
    'crossed resets use the IDs advertised when the requests were sent',
    () async {
      await startReset();
      await a.transport.enableDiscovery(device('c'), {device('b')});
      direct(DirectMessageReset.request);
      await flushMessages();
      expect(proxy.direct.single, DirectMessageReset.request);
      expect(a.peers.single.peerDiscoveryId, device('b'));
    },
  );

  test('a crossed request survives removal from the outgoing filter', () async {
    await Future.wait([a.start(dial: false), b.start(dial: false)]);
    await flushMessages();
    await a.enable();
    await b.enable();
    await a.transport.enableDiscovery(device('a'), {});
    await flushMessages();
    expect(a.peers.single.isInitiator, !b.peers.single.isInitiator);
    b.peers.single.channel.sink.add(Uint8List.fromList([7]));
    expect(await a.peers.single.channel.stream.first, [7]);
  });

  test(
    'crossed resets with identical discovery IDs close the channel',
    () async {
      await a.start();
      inject(
        ProxyServerMessageDiscovery(socketId: 99, discoveryId: device('a')),
      );
      direct(DirectMessageReset.request);
      await flushMessages();
      expect(a.peers, isEmpty);
      expect(proxy.direct.last, isA<DirectMessageClose>());
    },
  );

  test('subscription cancellation closes both ends without an echo', () async {
    await connect();
    await a.peers.single.channel.stream.listen(null).cancel();
    await b.peers.single.channel.sink.done;
    await flushMessages();
    expect(proxy.direct.whereType<DirectMessageClose>(), hasLength(1));
  });

  test('invalid direct payloads leave peer channels open', () async {
    await a.close();
    final logger = RecordingLogger();
    a = TestTransport(proxy, clock, 'a', logger: logger);
    await connect();
    inject(
      ProxyServerMessageDirect(
        socketId: proxy.sockets['b']!,
        data: Uint8List.fromList([255]),
      ),
    );
    b.peers.single.channel.sink.add(Uint8List.fromList([42]));
    expect(await a.peers.single.channel.stream.first, [42]);
    expect(a.errors, isEmpty);
    expect(
      logger.entries.where((e) => e.level == LogLevel.warning),
      hasLength(1),
    );
  });

  test('socket keepalives sustain an idle connection', () async {
    await connect();
    for (var i = 0; i < 12; i++) {
      await clock.elapse(const Duration(seconds: 10));
      for (final actor in ['a', 'b']) {
        proxy.injectRaw(
          actor,
          ProxyServerMessage.codec.toBinary(
            const ProxyServerMessageKeepalive(),
          ),
        );
      }
      await flushMessages();
    }
    a.peers.single.channel.sink.add(Uint8List(0));
    expect(await b.peers.single.channel.stream.first, isEmpty);
    expect(proxy.direct.whereType<DirectMessageData>(), hasLength(1));
  });

  test(
    'simultaneous closure permits a fresh dial on the same sockets',
    () async {
      await connect();
      await Future.wait([
        a.peers.single.channel.sink.close(),
        b.peers.single.channel.sink.close(),
      ]);
      await a.transport.enableDiscovery(device('a'), {});
      await a.enable();
      await flushMessages();
      expect(a.peers, hasLength(2));
      expect(b.peers, hasLength(2));
      a.peers.last.channel.sink.add(Uint8List(0));
      expect(await b.peers.last.channel.stream.first, isEmpty);
    },
  );

  test('socket expiry terminates idle peer channels', () async {
    await connect();
    await clock.elapse(const Duration(seconds: 20));
    await a.peers.single.channel.sink.done;
    await b.peers.single.channel.sink.done;
    expect([...a.errors, ...b.errors], contains(isA<TimeoutException>()));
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

  test('idle sockets send keepalives and expire without a reply', () async {
    await a.start();
    await clock.elapse(const Duration(seconds: 10));
    expect(proxy.sent.last, isA<ProxyClientMessageKeepalive>());
    await clock.elapse(const Duration(seconds: 10));
    expect(a.errors.single, isA<TimeoutException>());
    expect(clock.activeTimers, 0);
  });
  test('traffic postpones keepalive', () async {
    await connect();
    await clock.elapse(const Duration(seconds: 5));
    a.peers.single.channel.sink.add(Uint8List(0));
    await clock.elapse(const Duration(seconds: 5));
    expect(proxy.sent.whereType<ProxyClientMessageKeepalive>(), hasLength(1));
  });
  test('changing both advertisements preserves open channels', () async {
    await connect();
    await a.transport.enableDiscovery(device('c'), {});
    await b.transport.enableDiscovery(device('d'), {});
    await flushMessages();
    a.peers.single.channel.sink.add(Uint8List(0));
    expect(await b.peers.single.channel.stream.first, isEmpty);
  });
  test('two sockets advertising one ID yield independent candidates', () async {
    await connect();
    final other = TestTransport(proxy, clock, 'b');
    addTearDown(other.close);
    await other.start(dial: false);
    await flushMessages();
    await other.close();
    expect(a.peers, hasLength(2));
    expect(a.peers.first.channel, isNot(same(a.peers.last.channel)));
  });
  for (final failure in [false, true]) {
    test(
      'socket ${failure ? 'failure' : 'closure'} ends discovery before peers',
      () async {
        await connect();
        final peerDone = a.peers.single.channel.sink.done.then((_) {
          expect(a.finished.isCompleted, isTrue);
        });
        if (failure) {
          proxy.connections['a']!.sink.addError(
            const FormatException('socket failed'),
          );
        } else {
          unawaited(proxy.connections['a']!.sink.close());
        }
        await peerDone;
        expect(a.errors, failure ? [isA<FormatException>()] : isEmpty);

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
      (entry) => entry.level == LogLevel.error,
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
