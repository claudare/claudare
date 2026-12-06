import 'package:claudare_crypto/crypto.dart';

class EventId {
  final PublicKey actor;
  final int sequence;

  new(this.actor, this.sequence);
}
