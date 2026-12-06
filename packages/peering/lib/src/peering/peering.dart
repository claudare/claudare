import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/src/identity_store/identity_store.dart';

import 'events.dart';
import 'state.dart';

class Peering {
  final EventLog _eventLog;
  final IdentityStore _identityStore;

  Ess<PeeringEvent, PeeringState>? _ess;
  bool _needsSetup = true;

  new({required this._eventLog, required this._identityStore});

  Future<void> init() async {
    if (_ess != null) {
      throw StateError('already initialized');
    }
    final actor = (await _identityStore.getOrDefault()).publicKey;
    final ess = Ess(
      store: _eventLog,
      actor: actor,
      codec: PeeringEventCodec(),
      factory: PeeringStateFactory(),
    );
    _needsSetup = (await ess.latest()).query(actor).getPeer(actor) == null;
    _ess = ess;
  }

  bool get needsSetup {
    return _needsSetup;
  }

  Ess<PeeringEvent, PeeringState> get _readyEss {
    if (_ess == null) throw StateError('Not initialized');
    if (_needsSetup) throw StateError('Not setup');
    return _ess!;
  }

  Future<void> selfRegister(String name) async {
    if (_ess == null) {
      throw StateError('Not initialized');
    }
    await _ess!.add(PeerSelfRegistered(actor: _ess!.actor, name: name));
    _needsSetup = false;
  }

  Future<void> acceptPeer(PublicKey actor) async {
    await _readyEss.add(PeerAccepted(actor: actor));
  }

  Future<void> renamePeer(PublicKey actor, String newName) async {
    await _readyEss.add(PeerRenamed(actor: actor, newName: newName));
  }

  Future<void> removePeer(PublicKey actor) async {
    await _readyEss.add(PeerRemoved(actor: actor));
  }

  Future<PeeringQuery> get query async {
    final ess = _readyEss;
    return (await ess.latest()).query(ess.actor);
  }

  /// Expose the replication for syncing.
  ReplicationEss replication() {
    return _readyEss;
  }
}
