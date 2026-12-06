import 'package:claudare_crypto/crypto.dart';

abstract interface class IdentityStore {
  Future<StaticKeyPair> getOrDefault();
}
