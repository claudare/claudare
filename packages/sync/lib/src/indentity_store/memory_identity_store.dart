import 'package:claudare_crypto/crypto.dart';

import 'identity_store.dart';

class MemoryIdentityStore implements IdentityStore {
  LocalIdentity? _value;

  new(this._value);

  @override
  Future<LocalIdentity?> get() async {
    return _value;
  }

  @override
  Future<void> set(LocalIdentity value) async {
    _value = value;
  }
}
