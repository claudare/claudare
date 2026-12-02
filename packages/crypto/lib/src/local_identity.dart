import 'public_key.dart';

/// [LocalIdentity] is stored in the secure device storage
class LocalIdentity {
  /// [PublicKey] is our public key. For the current prototype, there is no
  /// private keys. There is no verification or encryption.
  final PublicKey publicKey;

  const new({required this.publicKey});

  factory LocalIdentity.secureRandom() {
    return LocalIdentity(publicKey: PublicKey.secureRandom());
  }
}
