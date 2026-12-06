import 'package:claudare_crypto/crypto.dart';

sealed class PairingMessage {}

class Relay {
  final String url;
  final String group;

  new({required this.url, required this.group});
}

// TODO: serialization
class PairingMessageInitiate extends PairingMessage {
  final PublicKey initiator;
  final String token;
  final Relay relay;

  new({required this.initiator, required this.token, required this.relay});
}

// TODO: serialization
class PairingMessageAccept extends PairingMessage {
  final PublicKey acceptor;
  final String token;

  new({required this.acceptor, required this.token});
}
