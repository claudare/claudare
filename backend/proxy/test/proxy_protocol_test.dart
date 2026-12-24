import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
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

  test('direct messages reach the addressed transport', () async {
    final sender = await _ProxyClient.connect(baseUrl, 'sender', 'group');
    final receiver = await _ProxyClient.connect(baseUrl, 'receiver', 'group');

    sender.send(
      const ProxyMessageData(
        connectionId: 'connection',
        transportId: 'receiver',
        data: 'direct payload',
      ),
    );

    final received = await receiver.receive() as ProxyMessageData;
    expect(received.connectionId, 'connection');
    expect(received.data, 'direct payload');
  });

  test('discovery reaches all transports in the sender group', () async {
    final sender = await _ProxyClient.connect(baseUrl, 'sender', 'group');
    final receiver = await _ProxyClient.connect(baseUrl, 'receiver', 'group');

    sender.send(const ProxyMessageDiscovery(transportId: 'ignored'));

    for (final client in [sender, receiver]) {
      final received = await client.receive();
      expect(received, isA<ProxyMessageDiscovery>());
      expect(received.transportId, 'sender');
    }
  });

  for (final message in const [
    ProxyMessageDiscovery(transportId: 'outsider'),
    ProxyMessageConnectRequest(transportId: 'outsider'),
    ProxyMessageConnect(transportId: 'outsider', connectionId: 'id'),
    ProxyMessageData(
      transportId: 'outsider',
      connectionId: 'id',
      data: 'payload',
    ),
    ProxyMessageDisconnect(transportId: 'outsider', connectionId: 'id'),
  ]) {
    test('${message.runtimeType} stays within its group', () async {
      final sender = await _ProxyClient.connect(baseUrl, 'sender', 'first');
      final outsider = await _ProxyClient.connect(
        baseUrl,
        'outsider',
        'second',
      );

      sender.send(message);
      if (message is ProxyMessageDiscovery) {
        await sender.receive();
      }
      // Wait for the server to process the preceding message.
      sender.send(
        const ProxyMessageData(
          connectionId: 'id',
          transportId: 'sender',
          data: 'processed',
        ),
      );
      expect((await sender.receive() as ProxyMessageData).data, 'processed');

      // Any leaked message would arrive before this same-group marker.
      outsider.send(
        const ProxyMessageData(
          connectionId: 'id',
          transportId: 'outsider',
          data: 'marker',
        ),
      );
      expect((await outsider.receive() as ProxyMessageData).data, 'marker');
    });

    test('${message.runtimeType} identifies the connected sender', () async {
      final sender = await _ProxyClient.connect(baseUrl, 'sender', 'group');
      final receiver = await _ProxyClient.connect(baseUrl, 'outsider', 'group');
      sender.send(message);

      final received = await receiver.receive();
      expect(received.runtimeType, message.runtimeType);
      expect(received.transportId, 'sender');
    });
  }

  test(
    'direct routing distinguishes identical IDs in separate groups',
    () async {
      final first = await _ProxyClient.connect(baseUrl, 'receiver', 'first');
      final second = await _ProxyClient.connect(baseUrl, 'receiver', 'second');

      first.send(
        const ProxyMessageData(
          connectionId: 'id',
          transportId: 'receiver',
          data: 'first payload',
        ),
      );
      second.send(
        const ProxyMessageData(
          connectionId: 'id',
          transportId: 'receiver',
          data: 'second payload',
        ),
      );

      expect((await first.receive() as ProxyMessageData).data, 'first payload');
      expect(
        (await second.receive() as ProxyMessageData).data,
        'second payload',
      );
    },
  );
}

class _ProxyClient {
  final WebSocket _socket;
  final StreamIterator<dynamic> _messages;

  _ProxyClient(this._socket) : _messages = StreamIterator(_socket);

  static Future<_ProxyClient> connect(
    Uri baseUrl,
    String actor,
    String group,
  ) async {
    final socket = await WebSocket.connect(
      baseUrl.toString(),
      headers: ProxyInit(transportId: actor, group: group).toHeaders(),
    );
    final client = _ProxyClient(socket);
    addTearDown(() async {
      await socket.close();
      await client._messages.cancel();
    });
    return client;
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
