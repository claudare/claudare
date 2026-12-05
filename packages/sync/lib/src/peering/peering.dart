import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:sync/src/peering/peering_store/peer_store.dart';

// this does need to have a way to do networking... it is quite important
class Peering {
  final PeerStore _store;
  PeerState? _state;
  final _changes = StreamController<PeerState>.broadcast();

  new(this._store);

  /// Adds a peer to the identity store. Double addition is not allowed.
  /// Throws when peer with the given identity already exists.
  Future<void> addPeer(PublicKey key, PeerData data) async {
    if (_state == null) throw StateError('no state. did you initialize?');
    if (_state!.peers[key] != null) {
      throw StateError('duplicate peer');
    }

    // TODO: this is bad ordering
    _state!.peers[key] = data;
    await _store.setState(_state!);
    _changes.add(_state!);
  }

  Future<void> editPeer(PublicKey key, PeerData data) async {
    if (_state == null) throw StateError('no state. did you initialize?');
    //
  }

  Future<void> removePeer(PublicKey key) async {
    if (_state == null) throw StateError('no state. did you initialize?');
    //
  }

  Future<void> applyStateUpdate(PeerState state) async {
    // TODO: need to check things...
    // the state is applied by actually looking at the data structure
    await _store.setState(state);
    _state = state;

    _changes.add(_state!);
  }

  Future<PeerState> getState(PeerState state) async {
    _state ??= await _store.getState();
    return _state!;
  }
}
