import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';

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
    : name = state.name.value,
      removed = state.removed,
      accepted = state.accepted;
}

/// Keeps the string written by the greatest full event version.
class _LwwString {
  Dvv _version = Dvv.zero();
  String value = '';

  void assign(String candidate, Dvv dep, EventId id) {
    final version = dep.clone()..setSequence(id.actor, id.sequence);
    if (version.compareTo(_version) > 0) {
      value = candidate;
      _version = version;
    }
  }
}

class _PeerState {
  final name = _LwwString();
  bool removed = false;
  bool accepted = false;
}

class PeeringState implements State<PeeringEvent> {
  final _peers = <PublicKey, _PeerState>{};

  @override
  void apply(EventEnvelope<PeeringEvent> envelope) {
    final actor = envelope.event.actor;
    final peer = _peers[actor];
    switch (envelope.event) {
      case PeerSelfRegistered(:final name):
        final entry = _peers.putIfAbsent(actor, _PeerState.new);
        entry.name.assign(name, envelope.dep, envelope.id);
      case PeerRenamed(:final newName):
        if (peer == null) throw Exception('peer missing');
        peer.name.assign(newName, envelope.dep, envelope.id);
      case PeerRemoved():
        if (peer == null) throw Exception('peer missing');
        peer.removed = true;
      case PeerAccepted():
        final entry = _peers.putIfAbsent(actor, _PeerState.new);
        entry.accepted = true;
    }
  }

  PeeringQuery query(PublicKey ownActor) => PeeringQuery._(
    Map.unmodifiable({
      for (final entry in _peers.entries)
        entry.key: PeerData._fromState(entry.key, entry.value),
    }),
    ownActor,
  );
}

/// A snapshot of peer membership from the local actor's perspective.
class PeeringQuery {
  final Map<PublicKey, PeerData> _peers;
  final PublicKey _ownActor;

  new _(this._peers, this._ownActor);

  PeerData? getPeer(PublicKey actor) {
    return _peers[actor];
  }

  PeerData ownPeer() {
    final peer = getPeer(_ownActor);
    if (peer == null) throw StateError('Own peer not found');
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
}

class PeeringStateFactory implements StateFactory<PeeringEvent, PeeringState> {
  @override
  PeeringState create() {
    return PeeringState();
  }
}
