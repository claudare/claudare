import 'dart:convert';

import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  for (final (description, json) in <(String, Object?)>[
    ('non-object', []),
    ('missing destination', {'type': 'discovery'}),
    ('missing connection ID', {'type': 'connect', 'transportId': 'a'}),
    (
      'zero connection ID',
      {'type': 'connect', 'transportId': 'a', 'connectionId': 0},
    ),
    (
      'invalid payload',
      {'type': 'data', 'transportId': 'sender', 'connectionId': 1, 'data': 42},
    ),
  ]) {
    test('$description throws FormatException', () {
      expect(() => ProxyMessage.fromJson(json), throwsFormatException);
    });
  }

  for (final original in const [
    ProxyMessageDiscovery(transportId: 'a'),
    ProxyMessageConnectRequest(transportId: 'a'),
    ProxyMessageConnect(transportId: 'a', connectionId: 1),
    ProxyMessageData(transportId: 'a', connectionId: 1, data: 'AA=='),
    ProxyMessageDisconnect(transportId: 'a', connectionId: 1),
  ]) {
    test('${original.toJson()} survives a JSON round trip', () {
      final decoded = ProxyMessage.fromJson(
        jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
      );

      expect(decoded.runtimeType, original.runtimeType);
      expect(decoded.toJson(), original.toJson());
    });
  }

  test('missing message type throws FormatException', () {
    expect(
      () => ProxyMessage.fromJson({'transportId': 'sender', 'data': 'payload'}),
      throwsFormatException,
    );
  });

  for (final type in [null, 'unknown', 1]) {
    test('unsupported message type $type throws FormatException', () {
      expect(
        () => ProxyMessage.fromJson({
          'type': type,
          'transportId': 'sender',
          'data': 'payload',
        }),
        throwsFormatException,
      );
    });
  }
}
