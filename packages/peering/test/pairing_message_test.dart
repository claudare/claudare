import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';
import 'package:test/test.dart';

void main() {
  test('pairing message survives a byte round trip', () {
    final message = PairingMessage(
      initiator: PublicKey.staticValue(42),
      token: 'pairing-token',
      relay: Relay(url: 'wss://relay.example', group: 'notes'),
    );

    final decoded = PairingMessage.fromBytes(message.toBytes());

    expect(decoded.initiator, message.initiator);
    expect(decoded.token, message.token);
    expect(decoded.relay.url, message.relay.url);
    expect(decoded.relay.group, message.relay.group);
  });
}
