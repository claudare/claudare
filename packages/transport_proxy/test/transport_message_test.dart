import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  for (final (description, json) in <(String, Object?)>[
    ('non-object', []),
    ('missing session', {'type': 'handshake'}),
    ('empty session', {'type': 'keepalive', 'sessionId': ''}),
    ('invalid payload', {'type': 'data', 'sessionId': 's', 'data': 42}),
  ]) {
    test('$description throws FormatException', () {
      expect(() => TransportMessage.fromJson(json), throwsFormatException);
    });
  }

  for (final message in <TransportMessage>[
    const TransportMessageDiscovery(),
    const TransportMessageHandshake('session-1'),
    const TransportMessageHandshakeAck('session-1'),
    TransportMessageData(
      sessionId: 'session-1',
      data: Uint8List.fromList([0, 128, 255]),
    ),
    const TransportMessageKeepalive('session-1'),
    const TransportMessageClose('session-1'),
  ]) {
    final type = message.toJson()['type'];

    test('$type preserves its fields through a JSON round trip', () {
      final decoded = TransportMessage.fromJson(
        jsonDecode(jsonEncode(message.toJson())) as Map<String, dynamic>,
      );

      expect(decoded.runtimeType, message.runtimeType);
      expect(decoded.toJson(), message.toJson());
    });
  }

  test('bad message throws FormatException', () {
    expect(
      () => TransportMessage.fromJson({'bad': 'message'}),
      throwsFormatException,
    );
  });

  test('bad message type throws FormatException', () {
    expect(
      () => TransportMessage.fromJson({'type': 'bad'}),
      throwsFormatException,
    );
  });
}
