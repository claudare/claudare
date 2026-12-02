import 'package:claudare_crypto/crypto.dart';

abstract interface class IdentityStore {
  Future<LocalIdentity?> get();
  Future<void> set(LocalIdentity value);
}
