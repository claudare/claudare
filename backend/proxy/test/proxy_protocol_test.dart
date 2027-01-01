import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:proxy/proxy.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  late Uri baseUrl;

  setUp(() async {
    final server = await shelf_io.serve(
      createRouter(logger: const NoopLogger()).call,
      InternetAddress.loopbackIPv4,
      0,
    );
    baseUrl = Uri.parse('ws://127.0.0.1:${server.port}/');
    addTearDown(() => server.close(force: true));
  });

  test(
    'proxy closes an upgraded socket without a negotiated subprotocol',
    () async {
      final socket = await WebSocket.connect(
        baseUrl.toString(),
        headers: ProxyInit(group: 'pair').toHeaders(),
      );
      addTearDown(socket.close);
      await expectLater(socket, emitsDone);
      expect(socket.closeCode, ProxyCloseReason.protocolMismatch.value);
    },
  );

  test('proxy transports exchange data after both withdraw', () async {
    final config = ProxyTransportConfig(url: baseUrl.toString(), group: 'pair');
    final first = ProxyTransport(config: config, logger: const NoopLogger());
    final second = ProxyTransport(config: config, logger: const NoopLogger());
    addTearDown(first.close);
    addTearDown(second.close);
    final one = Uuid4.staticValue(1);
    final two = Uuid4.staticValue(2);
    final outgoing = first.candidateConnections.first;
    final incoming = second.candidateConnections.first;
    await Future.wait([first.start(), second.start()]);
    await first.enableDiscovery(one, {two});
    await second.enableDiscovery(two, {});
    final sender = await outgoing;
    final receiver = await incoming;
    expect(sender.peerDiscoveryId, two);
    expect(receiver.isInitiator, isFalse);
    await first.disableDiscovery();
    await second.disableDiscovery();
    sender.channel.sink.add(utf8.encode('record'));
    expect(await receiver.channel.stream.map(utf8.decode).first, 'record');
  });

  final a = Uuid4.staticValue(1);
  final b = Uuid4.staticValue(2);

  test(
    'simultaneous restarts reuse the sockets without leaking old records',
    () async {
      final config = ProxyTransportConfig(
        url: baseUrl.toString(),
        group: 'pair',
      );
      final first = ProxyTransport(config: config, logger: const NoopLogger());
      final second = ProxyTransport(config: config, logger: const NoopLogger());
      addTearDown(first.close);
      addTearDown(second.close);
      final left = StreamIterator(first.candidateConnections);
      final right = StreamIterator(second.candidateConnections);
      addTearDown(left.cancel);
      addTearDown(right.cancel);

      Future<void> connect() async {
        await Future.wait([
          first.enableDiscovery(a, {b}),
          second.enableDiscovery(b, {a}),
        ]);
        expect(await left.moveNext(), isTrue);
        expect(await right.moveNext(), isTrue);
        expect(left.current.peerDiscoveryId, b);
        expect(right.current.isInitiator, isFalse);
      }

      await Future.wait([first.start(), second.start()]);
      await connect();
      await first.enableDiscovery(a, {});
      await second.enableDiscovery(b, {});
      left.current.channel.sink.add(utf8.encode('old'));
      await Future.wait([
        left.current.channel.sink.close(),
        right.current.channel.sink.close(),
      ]);
      await connect();
      left.current.channel.sink.add(utf8.encode('fresh'));
      expect(
        await right.current.channel.stream.map(utf8.decode).first,
        'fresh',
      );
    },
  );

  test('redialing one socket pair leaves another channel open', () async {
    final config = ProxyTransportConfig(url: baseUrl.toString(), group: 'room');
    final c = Uuid4.staticValue(3);
    final hub = ProxyTransport(config: config, logger: const NoopLogger());
    final first = ProxyTransport(config: config, logger: const NoopLogger());
    final second = ProxyTransport(config: config, logger: const NoopLogger());
    final channels = StreamIterator(hub.candidateConnections);
    final paired = StreamIterator(first.candidateConnections);
    final independent = second.candidateConnections.first;
    addTearDown(channels.cancel);
    addTearDown(paired.cancel);
    for (final transport in [hub, first, second]) {
      addTearDown(transport.close);
      await transport.start();
    }
    await hub.enableDiscovery(a, {b, c});
    await first.enableDiscovery(b, {});
    expect(await channels.moveNext(), isTrue);
    expect(await paired.moveNext(), isTrue);
    final original = channels.current;
    await second.enableDiscovery(c, {});
    expect(await channels.moveNext(), isTrue);
    final other = channels.current;
    await original.channel.sink.close();
    await paired.current.channel.sink.done;
    await hub.enableDiscovery(a, {c});
    await hub.enableDiscovery(a, {b, c});
    expect(await channels.moveNext(), isTrue);
    expect(await paired.moveNext(), isTrue);
    paired.current.channel.sink.add(Uint8List.fromList([0, 255]));
    other.channel.sink.add(Uint8List(0));
    expect(await channels.current.channel.stream.first, [0, 255]);
    expect(await (await independent).channel.stream.first, isEmpty);
  });

  test('a reconnect replaces only the departed channel', () async {
    final config = ProxyTransportConfig(url: baseUrl.toString(), group: 'pair');
    ProxyTransport create() {
      final transport = ProxyTransport(
        config: config,
        logger: const NoopLogger(),
      );
      addTearDown(transport.close);
      return transport;
    }

    final survivor = create();
    final channels = StreamIterator(survivor.candidateConnections);
    addTearDown(channels.cancel);
    await survivor.start();
    await survivor.enableDiscovery(a, {b});
    final first = create();
    await first.start();
    await first.enableDiscovery(b, {});
    expect(await channels.moveNext(), isTrue);
    final original = channels.current;
    await first.close();
    await original.channel.sink.done;
    final next = create();
    final receiver = next.candidateConnections.first;
    await next.start();
    await next.enableDiscovery(b, {});
    expect(await channels.moveNext(), isTrue);
    channels.current.channel.sink.add(Uint8List.fromList([0, 255]));
    expect(await (await receiver).channel.stream.first, [0, 255]);
  });

  Future<_ProxyClient> join() => _ProxyClient.connect(baseUrl, 'group');

  test(
    'snapshot and updates include conflicting IDs until withdrawal',
    () async {
      final first = await join();
      final observer = await join();
      first.advertise(a);
      final original = await observer.discovery();
      final duplicate = await join();
      expect((await duplicate.discovery()).socketId, original.socketId);
      duplicate.advertise(a);
      final other = await observer.discovery();
      expect(other.discoveryId, a);
      expect(other.socketId, isNot(original.socketId));
      first.advertise(a);
      first.advertise(b);
      expect((await observer.discovery()).discoveryId, b);
      first.send(const ProxyClientMessageWithdraw());
      expect(
        (await observer.receive() as ProxyServerMessageWithdraw).socketId,
        original.socketId,
      );
      await first._socket.close();
      expect(
        (await observer.receive() as ProxyServerMessageLeft).socketId,
        original.socketId,
      );
    },
  );
  test(
    'direct payloads are forwarded unchanged with the source socket ID',
    () async {
      final sender = await join();
      final receiver = await join();
      sender.advertise(a);
      final source = await receiver.discovery();
      receiver.advertise(b);
      final target = await sender.discovery();
      final unknown = Uint8List.fromList([255, 0, 1, 128]);
      sender.send(
        ProxyClientMessageDirect(socketId: target.socketId, data: unknown),
      );
      final frame = await receiver.receive() as ProxyServerMessageDirect;
      expect(frame.socketId, source.socketId);
      expect(frame.data, unknown);
    },
  );

  test('a socket can send and receive before advertising', () async {
    final sender = await join();
    final receiver = await join();
    receiver.advertise(b);
    final target = await sender.discovery();

    sender.data(target.socketId, 1);
    final request = await receiver.receive() as ProxyServerMessageDirect;
    expect(request.data, [1]);
    receiver.data(request.socketId, 2);
    final reply = await sender.receive() as ProxyServerMessageDirect;
    expect(reply.socketId, target.socketId);
    expect(reply.data, [2]);
  });

  test('a socket can send a direct message to itself', () async {
    final sender = await join();
    final observer = await join();
    sender.advertise(a);
    final source = await observer.discovery();

    sender.data(source.socketId, 1);
    final frame = await sender.receive() as ProxyServerMessageDirect;
    expect(frame.socketId, source.socketId);
    expect(frame.data, [1]);
  });

  test('Left identifies a socket that never advertised', () async {
    final observer = await join();
    final sender = await join();
    observer.advertise(a);
    final target = await sender.discovery();
    sender.data(target.socketId, 1);
    final source = await observer.receive() as ProxyServerMessageDirect;

    await sender._socket.close();
    final left = await observer.receive() as ProxyServerMessageLeft;
    expect(left.socketId, source.socketId);
  });

  test('stale destinations cannot reach replacement sockets', () async {
    final sender = await join();
    final receiver = await join();
    receiver.advertise(b);
    final old = await sender.discovery();
    await receiver._socket.close();
    expect(await sender.receive(), isA<ProxyServerMessageLeft>());
    final replacement = await join();
    replacement.advertise(b);
    final current = await sender.discovery();
    expect(current.socketId, isNot(old.socketId));
    sender.advertise(a);
    final source = await replacement.discovery();
    sender.data(old.socketId, 1);
    sender.data(current.socketId, 2);
    final frame = await replacement.receive() as ProxyServerMessageDirect;
    expect(frame.socketId, source.socketId);
    expect(frame.data, [2]);
  });
  test('unrelated groups do not receive advertisements', () async {
    final observer = await join();
    final other = await _ProxyClient.connect(baseUrl, 'other');
    other.advertise(a);
    final sender = await join();
    sender.advertise(b);
    expect((await observer.discovery()).discoveryId, b);
  });
  test('ninth socket receives room full', () async {
    for (var i = 0; i < 8; i++) {
      await join();
    }
    final last = await join();
    expect(await last._messages.moveNext(), isFalse);
    expect(last._socket.closeCode, ProxyCloseReason.roomFull.value);
  });
  test('malformed binary closes only the sender', () async {
    final observer = await join();
    final sender = await join();
    sender.advertise(a);
    await observer.discovery();
    sender._socket.add([1]);
    expect(await sender._messages.moveNext(), isFalse);
    expect(sender._socket.closeCode, ProxyCloseReason.badMessage.value);
    expect(await observer.receive(), isA<ProxyServerMessageLeft>());
  });
}

class _ProxyClient {
  final WebSocket _socket;
  final StreamIterator<dynamic> _messages;

  _ProxyClient(this._socket) : _messages = StreamIterator(_socket);

  static Future<_ProxyClient> connect(Uri baseUrl, String group) async {
    final socket = await WebSocket.connect(
      baseUrl.toString(),
      protocols: const [ProxyInit.subprotocol],
      headers: ProxyInit(group: group).toHeaders(),
    );
    final client = _ProxyClient(socket);
    addTearDown(() async {
      await socket.close();
      await client._messages.cancel();
    });
    return client;
  }

  void advertise(Uuid4 id) =>
      send(ProxyClientMessageDiscovery(discoveryId: id));
  void data(int socketId, int value) => send(
    ProxyClientMessageDirect(
      socketId: socketId,
      data: Uint8List.fromList([value]),
    ),
  );
  void send(ProxyClientMessage message) =>
      _socket.add(ProxyClientMessage.codec.toBinary(message));
  Future<ProxyServerMessageDiscovery> discovery() async =>
      await receive() as ProxyServerMessageDiscovery;
  Future<ProxyServerMessage> receive() async {
    final hasMessage = await _messages.moveNext().timeout(
      const Duration(seconds: 5),
    );
    if (!hasMessage) {
      throw StateError('Proxy connection closed before receiving a message');
    }
    return ProxyServerMessage.codec.fromBinary(_messages.current as Uint8List);
  }
}
