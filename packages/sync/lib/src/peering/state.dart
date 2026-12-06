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

  PeeringQuery get query => PeeringQuery._(
    List.unmodifiable([
      for (final entry in _peers.entries)
        PeerData(
          actor: entry.key,
          name: entry.value.name.value,
          removed: entry.value.removed,
          accepted: entry.value.accepted,
        ),
    ]),
  );
}

class PeeringQuery {
  final List<PeerData> _peers;

  new _(this._peers);

  List<PeerData> allPeers() {
    return _peers;
  }

  List<PublicKey> activePeers() {
    return List.unmodifiable(
      _peers.where((p) => p.accepted && !p.removed).map((p) => p.actor),
    );
  }
}

class PeeringStateFactory implements StateFactory<PeeringEvent, PeeringState> {
  @override
  PeeringState create() {
    return PeeringState();
  }
}
