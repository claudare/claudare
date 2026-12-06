import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';

import 'events.dart';

class PeerData {
  final PublicKey actor;
  final String name;
  final bool removed;

  new({required this.actor, this.name = '', this.removed = false});
}

class PeeringState implements State<PeeringEvent> {
  final _peers = <PublicKey, PeerData>{};

  @override
  void apply(EventEnvelope<PeeringEvent> envelope) {
    final actor = envelope.event.actor;
    final peer = _peers[actor];
    switch (envelope.event) {
      case PeerAdded(:final name):
        // TODO: Resolve concurrent creations of the same peer.
        if (peer != null) throw Exception('peer already added');
        _peers[actor] = PeerData(actor: actor, name: name);
      case PeerRenamed(:final newName):
        if (peer == null) throw Exception('peer missing');
        // TODO: Apply only the latest rename.
        _peers[actor] = PeerData(
          actor: actor,
          name: newName,
          removed: peer.removed,
        );
      case PeerRemoved():
        if (peer == null) throw Exception('peer missing');
        _peers[actor] = PeerData(actor: actor, name: peer.name, removed: true);
    }
  }

  PeeringQuery get query => PeeringQuery._(List.unmodifiable(_peers.values));
}

class PeeringQuery {
  final List<PeerData> _peers;

  new _(this._peers);
  List<PeerData> allPeers() {
    return _peers;
  }

  List<PublicKey> activePeers() {
    return List.unmodifiable(
      _peers.where((p) => !p.removed).map((p) => p.actor),
    );
  }
}

class PeeringStateFactory implements StateFactory<PeeringEvent, PeeringState> {
  @override
  PeeringState create() {
    return PeeringState();
  }
}
