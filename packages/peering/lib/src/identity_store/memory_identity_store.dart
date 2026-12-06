import 'package:claudare_crypto/crypto.dart';

import 'identity_store.dart';

class MemoryIdentityStore implements IdentityStore {
  final StaticKeyPair _value;

  new(this._value);

  @override
  Future<StaticKeyPair> getOrDefault() async {
    return _value;
  }
}
