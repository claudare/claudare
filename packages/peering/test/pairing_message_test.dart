import 'dart:convert';

import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';

void main() {
  test('rejects a pairing message with incorrectly typed fields', () {
    final bytes = utf8.encode('{"initiator":42,"name":"Device","relay":{}}');
    expect(() => PairingMessage.fromBytes(bytes), throwsFormatException);
  });

  test('pairing message survives a byte round trip', () {
    final relay = ProxyTransportConfig(
      url: 'wss://relay.example',
      group: 'notes',
    );
    final message = PairingMessage(
      initiator: PublicKey.staticValue(42),
      name: 'Laptop',
      relay: relay,
    );

    final decoded = PairingMessage.fromBytes(message.toBytes());

    expect(decoded.initiator, message.initiator);
    expect(decoded.name, message.name);
    expect(decoded.relay?.url, relay.url);
    expect(decoded.relay?.group, relay.group);
  });
}
