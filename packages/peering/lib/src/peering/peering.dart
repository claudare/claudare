import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/src/pairing/pairing_message.dart';
import 'package:peering/src/peering/transport.dart';

import 'events.dart';
import 'state.dart';

/// Reasons a [PairingMessage] cannot be applied.
enum PairingRejection implements Exception { ownDevice, removedDevice }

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
    _needsSetup = state.query(_ess.actor).ownPeer() == null;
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

  /// Accepts the peer and applies any relay included in [message].
  Future<void> addPairingMessage(PairingMessage message) async {
    final snapshot = await query;
    final actor = message.initiator;
    if (actor == _ess.actor) throw PairingRejection.ownDevice;
    final peer = snapshot.getPeer(actor);
    if (peer?.removed == true) throw PairingRejection.removedDevice;
    if (peer?.accepted != true) await acceptPeer(actor);
    if ((peer == null || peer.name.isEmpty) && message.name.isNotEmpty) {
      await renamePeer(actor, message.name);
    }
    if (message.relay case final relay?) {
      final config = snapshot.proxyConfig();
      if (config?.url != relay.url || config?.group != relay.group) {
        await updateProxyTransport(relay);
      }
    }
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

  Future<PeeringQuery> get query async {
    final ess = _readyEss;
    return (await ess.latest()).query(ess.actor);
  }

  /// Expose the replication for syncing.
  ReplicationEss replication() {
    return _readyEss;
  }
}
