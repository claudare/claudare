import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
    'proxy transports exchange a record using discovered socket IDs',
    () async {
      final config = ProxyTransportConfig(
        url: baseUrl.toString(),
        group: 'pair',
      );
      final first = ProxyTransport(config: config, logger: const NoopLogger());
      final second = ProxyTransport(config: config, logger: const NoopLogger());
      addTearDown(first.close);
      addTearDown(second.close);
      final one = Uuid4.staticValue(1);
      final two = Uuid4.staticValue(2);
      final outgoing = first.candidateConnections.first;
      final incoming = second.candidateConnections.first;
      await Future.wait([first.start(), second.start()]);
      await first.enableDiscovery(one, [two]);
      await second.enableDiscovery(two, [one]);
      final sender = await outgoing;
      final receiver = await incoming;
      expect(sender.discoveryId, two);
      expect(receiver.discoveryId, one);
      sender.channel.sink.add(utf8.encode('record'));
      expect(await receiver.channel.stream.map(utf8.decode).first, 'record');
    },
  );

  final a = Uuid4.staticValue(1).toString();
  final b = Uuid4.staticValue(2).toString();

  test(
    'discovery identifies the registered socket throughout its group',
    () async {
      final sender = await _ProxyClient.connect(baseUrl, 'group');
      final receiver = await _ProxyClient.connect(baseUrl, 'group');
      sender.send(ProxyMessageDiscovery(discoveryId: a, socketId: 999));
      final announcement = await sender.receive() as ProxyMessageDiscovery;
      expect(announcement.socketId, isPositive);
      expect(announcement.socketId, isNot(999));
      expect((await receiver.receive()).toJson(), announcement.toJson());
      expect(announcement.discoveryId, a);
    },
  );

  test(
    'a late registration receives existing group members only once',
    () async {
      final owner = await _ProxyClient.connect(baseUrl, 'group');
      final socket = await owner.register(a);
      final outsider = await _ProxyClient.connect(baseUrl, 'other');
      await outsider.register(a);
      final newcomer = await _ProxyClient.connect(baseUrl, 'group');
      newcomer.send(ProxyMessageDiscovery(discoveryId: b));
      final replay = await newcomer.receive() as ProxyMessageDiscovery;
      expect(replay.discoveryId, a);
      expect(replay.socketId, socket);
      final own = await newcomer.receive() as ProxyMessageDiscovery;
      expect(own.discoveryId, b);
      expect(await newcomer.register(b), own.socketId);
    },
  );

  test('duplicate registration preserves the original socket', () async {
    final owner = await _ProxyClient.connect(baseUrl, 'group');
    final socket = await owner.register(a);
    final duplicate = await _ProxyClient.connect(baseUrl, 'group');
    duplicate.send(ProxyMessageDiscovery(discoveryId: a));
    expect(await duplicate._messages.moveNext(), isFalse);
    expect(duplicate._socket.closeCode, 4008);
    expect(await owner.register(a), socket);
  });

  test(
    'identical IDs in separate groups receive only their own traffic',
    () async {
      final first = await _ProxyClient.connect(baseUrl, 'first');
      final second = await _ProxyClient.connect(baseUrl, 'second');
      final one = await first.register(a);
      final two = await second.register(a);
      first.send(
        ProxyMessageData(socketId: two, connectionId: 1, data: 'wrong'),
      );
      first.send(ProxyMessageData(socketId: one, connectionId: 1, data: 'one'));
      expect((await first.receive() as ProxyMessageData).data, 'one');
      second.send(
        ProxyMessageData(socketId: two, connectionId: 1, data: 'two'),
      );
      expect((await second.receive() as ProxyMessageData).data, 'two');
    },
  );

  test(
    'direct frames identify the sender and discard stale destinations',
    () async {
      final sender = await _ProxyClient.connect(baseUrl, 'group');
      final source = await sender.register(a);
      final receiver = await _ProxyClient.connect(baseUrl, 'group');
      receiver.send(ProxyMessageDiscovery(discoveryId: b));
      final existing = await receiver.receive() as ProxyMessageDiscovery;
      expect(existing.discoveryId, a);
      expect(existing.socketId, source);
      final target = (await receiver.receive()).socketId!;
      final announced = await sender.receive();
      expect(announced.socketId, target);
      sender.send(
        ProxyMessageData(socketId: 999999, connectionId: 1, data: 'stale'),
      );
      for (final message in [
        ProxyMessageConnectRequest(socketId: target),
        ProxyMessageConnect(socketId: target, connectionId: 1),
        ProxyMessageData(socketId: target, connectionId: 1, data: 'payload'),
        ProxyMessageDisconnect(socketId: target, connectionId: 1),
      ]) {
        sender.send(message);
        expect(
          (await receiver.receive()).toJson(),
          message.toJson(senderSocket: source),
        );
      }
    },
  );
}

class _ProxyClient {
  final WebSocket _socket;
  final StreamIterator<dynamic> _messages;

  _ProxyClient(this._socket) : _messages = StreamIterator(_socket);

  static Future<_ProxyClient> connect(Uri baseUrl, String group) async {
    final socket = await WebSocket.connect(
      baseUrl.toString(),
      headers: ProxyInit(group: group).toHeaders(),
    );
    final client = _ProxyClient(socket);
    addTearDown(() async {
      await socket.close();
      await client._messages.cancel();
    });
    return client;
  }

  Future<int> register(String id) async {
    send(ProxyMessageDiscovery(discoveryId: id));
    final message = await receive() as ProxyMessageDiscovery;
    expect(message.discoveryId, id);
    return message.socketId!;
  }

  void send(ProxyMessage message) {
    _socket.add(jsonEncode(message.toJson()));
  }

  Future<ProxyMessage> receive() async {
    final hasMessage = await _messages.moveNext().timeout(
      const Duration(seconds: 5),
    );
    if (!hasMessage) {
      throw StateError('Proxy connection closed before receiving a message');
    }
    return ProxyMessage.fromJson(
      jsonDecode(_messages.current as String) as Map<String, dynamic>,
    );
  }
}
