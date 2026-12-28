import 'dart:convert';

import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  const id = '00000000-0000-4000-8000-000000000001';
  for (final (description, json) in <(String, Object?)>[
    ('non-object', []),
    ('invalid discovery ID', {'type': 'discovery', 'discoveryId': 'abc'}),
    ('missing socket ID', {'type': 'connectRequest', 'discoveryId': id}),
    ('missing destination', {'type': 'discovery'}),
    ('missing connection ID', {'type': 'connect', 'socketId': 1}),
    (
      'zero connection ID',
      {'type': 'connect', 'socketId': 1, 'connectionId': 0},
    ),
    (
      'invalid payload',
      {'type': 'data', 'socketId': 1, 'connectionId': 1, 'data': 42},
    ),
  ]) {
    test('$description throws FormatException', () {
      expect(() => ProxyMessage.fromJson(json), throwsFormatException);
    });
  }

  for (final original in const [
    ProxyMessageDiscovery(discoveryId: id, socketId: 1),
    ProxyMessageConnectRequest(socketId: 1),
    ProxyMessageConnect(socketId: 1, connectionId: 1),
    ProxyMessageData(socketId: 1, connectionId: 1, data: 'AA=='),
    ProxyMessageDisconnect(socketId: 1, connectionId: 1),
  ]) {
    test('${original.toJson()} survives a JSON round trip', () {
      final decoded = ProxyMessage.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );

      expect(
        original.toJson().containsKey('discoveryId'),
        original is ProxyMessageDiscovery,
      );
      expect(decoded.runtimeType, original.runtimeType);
      expect(decoded.toJson(), original.toJson());
    });
  }

  test('missing message type throws FormatException', () {
    expect(
      () => ProxyMessage.fromJson({'socketId': 1, 'data': 'payload'}),
      throwsFormatException,
    );
  });

  for (final type in [null, 'unknown', 1]) {
    test('unsupported message type $type throws FormatException', () {
      expect(
        () => ProxyMessage.fromJson({
          'type': type,
          'socketId': 1,
          'data': 'payload',
        }),
        throwsFormatException,
      );
    });
  }
}
