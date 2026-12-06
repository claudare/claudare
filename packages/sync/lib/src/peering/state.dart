import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';

import 'events.dart';

class PeerData {
  final PublicKey actor;
  String name;
  bool removed;

  new({required this.actor, required this.name, this.removed = false});
}

class PeeringState implements State<PeeringEvent> {
  final Map<PublicKey, PeerData> _peers = {};
  final _creationIds = <PublicKey, EventId>{};

  @override
  void apply(EventEnvelope<PeeringEvent> envelope) {
    final actor = envelope.event.actor;
    switch (envelope.event) {
      case PeerAdded(:final name):
        // TODO: Resolve concurrent creations of the same peer.
        if (_peers.containsKey(actor)) throw Exception('peer already added');
        _peers[actor] = PeerData(actor: actor, name: name);
        _creationIds[actor] = envelope.id;
      case PeerRenamed(:final newName):
        final peer = _peers[actor];
        if (peer == null) throw Exception('peer missing');
        // the renames still happen on removed peers
        // TODO: apply only the latest change...
        peer.name = newName;
      case PeerRemoved():
        final creation = _creationIds[actor];
        if (creation == null ||
            envelope.dep.getSequence(creation.actor) < creation.sequence) {
          throw Exception('removal requires peer creation');
        }
        // the removals still happen on removed peers
        _peers[actor]!.removed = true;
    }
  }

  PeeringQuery get query {
    return PeeringQuery._(this);
  }
}

class PeeringQuery {
  final PeeringState _state;

  new _(this._state);
  List<PeerData> allPeers() {
    return List.unmodifiable(_state._peers.values);
  }

  List<PublicKey> activePeers() {
    return List.unmodifiable(
      _state._peers.values.where((p) => !p.removed).map((p) => p.actor),
    );
  }
}

class PeeringStateFactory implements StateFactory<PeeringEvent, PeeringState> {
  @override
  PeeringState create() {
    return PeeringState();
  }
}
