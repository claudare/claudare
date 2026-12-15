import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/src/pairing/pairing_message.dart';
import 'package:peering/src/peering/transport.dart';

import 'events.dart';

class PeerData {
  final PublicKey actor;
  final String name;
  final bool removed;
  final bool accepted;

  new({
    required this.actor,
    this.name = '',
    this.removed = false,
    this.accepted = false,
  });

  new _fromState(this.actor, _PeerState state)
    : name = state.name.value!,
      removed = state.removed,
      accepted = state.accepted;
}

/// Keeps the string written by the greatest full event version.
class _LwwString {
  Dvv _version = Dvv.zero();
  String? _value;

  _LwwString(this._value);

  String? get value => _value;

  void assign(String? candidate, Dvv dep, EventId id) {
    final version = dep.clone()..setSequence(id.actor, id.sequence);
    if (version.compareTo(_version) > 0) {
      _value = candidate;
      _version = version;
    }
  }
}

class _PeerState {
  final name = _LwwString('');
  bool removed = false;
  bool accepted = false;
}

class _ProxyState {
  final url = _LwwString(null);
  final group = _LwwString(null);
}

class PeeringState implements State<PeeringEvent> {
  final _peers = <PublicKey, _PeerState>{};
  final _proxy = _ProxyState();

  @override
  void apply(EventEnvelope<PeeringEvent> envelope) {
    switch (envelope.event) {
      case PeerSelfRegistered(:final actor, :final name):
        final entry = _peers.putIfAbsent(actor, _PeerState.new);
        entry.name.assign(name, envelope.dep, envelope.id);
      case PeerRenamed(:final actor, :final newName):
        final peer = _peers[actor];
        if (peer == null) throw Exception('peer missing');
        peer.name.assign(newName, envelope.dep, envelope.id);
      case PeerRemoved(:final actor):
        final peer = _peers[actor];
        if (peer == null) throw Exception('peer missing');
        peer.removed = true;
      case PeerAccepted(:final actor):
        final entry = _peers.putIfAbsent(actor, _PeerState.new);
        entry.accepted = true;
      case ProxyUpdated(:final config):
        _proxy.url.assign(config?.url, envelope.dep, envelope.id);
        _proxy.group.assign(config?.group, envelope.dep, envelope.id);
    }
  }

  PeeringQuery query(PublicKey ownActor) => PeeringQuery._(
    Map.unmodifiable({
      for (final entry in _peers.entries)
        entry.key: PeerData._fromState(entry.key, entry.value),
    }),
    ownActor,
    _proxy.url.value == null
        ? null
        : ProxyTransportConfig(
            url: _proxy.url.value!,
            group: _proxy.group.value!,
          ),
  );
}

/// A snapshot of peer membership and transport settings.
class PeeringQuery {
  final Map<PublicKey, PeerData> _peers;
  final PublicKey _ownActor;
  final ProxyTransportConfig? _proxyConfig;

  new _(this._peers, this._ownActor, this._proxyConfig);

  PeerData? getPeer(PublicKey actor) {
    return _peers[actor];
  }

  PeerData? ownPeer() {
    final peer = getPeer(_ownActor);
    return peer;
  }

  /// Returns peer records other than the local actor's record.
  List<PeerData> otherPeers() {
    return List.unmodifiable(_peers.values.where((p) => p.actor != _ownActor));
  }

  /// Returns all other peers that can be replicated with.
  List<PublicKey> activePeers() {
    return List.unmodifiable(
      _peers.values
          .where((p) => p.accepted && !p.removed && p.actor != _ownActor)
          .map((p) => p.actor),
    );
  }

  ProxyTransportConfig? proxyConfig() {
    return _proxyConfig;
  }

  PairingMessage pairingMessage() {
    final own = ownPeer();
    if (own == null) {
      throw StateError('Own peer does not exist');
    }
    return PairingMessage(
      initiator: own.actor,
      name: own.name,
      relay: _proxyConfig,
    );
  }
}

class PeeringStateFactory implements StateFactory<PeeringEvent, PeeringState> {
  @override
  PeeringState create() {
    return PeeringState();
  }
}
