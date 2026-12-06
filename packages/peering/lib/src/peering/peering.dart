import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/src/peering/transport.dart';

import 'events.dart';
import 'state.dart';

class Peering {
  final Ess<PeeringEvent, PeeringState> _ess;
  bool _isInitialized = false;
  bool _needsSetup = true;

  new({required EventLog eventLog, required PublicKey actor})
    : _ess = Ess(
        store: eventLog,
        actor: actor,
        codec: PeeringEventCodec(),
        factory: PeeringStateFactory(),
      );

  Future<void> init() async {
    if (_isInitialized) {
      throw StateError('already initialized');
    }
    final state = await _ess.latest();
    _needsSetup = state.membershipQuery(_ess.actor).ownPeer() == null;
    _isInitialized = true;
  }

  bool get needsSetup {
    return _needsSetup;
  }

  Ess<PeeringEvent, PeeringState> get _readyEss {
    if (!_isInitialized) throw StateError('Not initialized');
    if (needsSetup) throw StateError('Not setup');
    return _ess;
  }

  Future<void> selfRegister(String name) async {
    if (!_isInitialized) {
      throw StateError('Not initialized');
    }
    await _ess.add(PeerSelfRegistered(actor: _ess.actor, name: name));
    _needsSetup = false;
  }

  Future<void> updateProxyTransport(ProxyTransportConfig? config) async {
    await _readyEss.add(ProxyUpdated(config: config));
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

  Future<MembershipQuery> get membership async {
    final ess = _readyEss;
    return (await ess.latest()).membershipQuery(ess.actor);
  }

  Future<TransportQuery> get transport async {
    return (await _readyEss.latest()).transportQuery();
  }

  /// Expose the replication for syncing.
  ReplicationEss replication() {
    return _readyEss;
  }
}
