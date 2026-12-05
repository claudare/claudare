import 'package:claudare_crypto/crypto.dart';

import 'identity_store.dart';

class MemoryIdentityStore implements IdentityStore {
  final LocalIdentity _value;

  new(this._value);

  @override
  Future<LocalIdentity> getOrDefault() async {
    return _value;
  }
}
