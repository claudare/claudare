import 'package:claudare_crypto/crypto.dart';

class StoredPeerData {
  final PublicKey key;
  final PeerData data;
  final int version;
  final bool deleted;

  new({
    required this.key,
    required this.data,
    required this.version,
    required this.deleted,
  });
}

class PeerData {
  /// [PublicKey] is the peer (also self) device identity.
  /// For now there is no verification or encryption. However, it will be an
  /// actual cryptographic public key.
  final String name;

  const new({required this.name});
}

/// [PeerState] holds the data on all peers, this device included.
class PeerState {
  final List<StoredPeerData> datas;

  new(this.datas);

  Map<PublicKey, PeerData> get activePeers {
    final out = <PublicKey, PeerData>{};
    for (final data in datas) {
      if (!data.deleted) {
        out[data.key] = data.data;
      }
    }
    return out;
  }

  List<PublicKey> get activeKeys {
    List<PublicKey> out = [];

    for (final data in datas) {
      if (!data.deleted) {
        out.add(data.key);
      }
    }
    return out;
  }

  List<PublicKey> get removedKeys {
    List<PublicKey> out = [];

    for (final data in datas) {
      if (data.deleted) {
        out.add(data.key);
      }
    }
    return out;
  }

  Map<PublicKey, PeerData> get removedPeers {
    final out = <PublicKey, PeerData>{};
    for (final data in datas) {
      if (data.deleted) {
        out[data.key] = data.data;
      }
    }
    return out;
  }
}

/// A centralized place to store local and remote peers identities.
abstract interface class PeerStore {
  Future<PeerState> getState();

  Future<void> setState(PeerState state);

  /// Delete all peers from the store.
  /// This function is use to reset the application
  Future<void> clear();
}
