import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:sync/src/peering/events.dart';
import 'package:sync/src/peering/state.dart';

class Peering {
  late final Ess<PeeringEvent, PeeringState> _ess;

  new({required EventLog eventLog, required PublicKey actor}) {
    _ess = Ess(
      store: eventLog,
      actor: actor,
      codec: PeeringEventCodec(),
      factory: PeeringStateFactory(),
    );
  }

  /// Events are commands in this case. No need to wrap every call.
  Future<void> command(PeeringEvent event) {
    return _ess.add(event);
  }

  Future<void> selfRegister(PeerData data) async {
    await _ess.add(PeerSelfRegistered(actor: data.actor, name: data.name));
  }

  Future<void> renamePeer(PublicKey actor, String newName) async {
    await _ess.add(PeerRenamed(actor: actor, newName: newName));
  }

  Future<void> removePeer(PublicKey actor) async {
    await _ess.add(PeerRemoved(actor: actor));
  }

  Future<PeeringQuery> get query async {
    return (await _ess.latest()).query;
  }

  /// Expose the replication for syncing.
  ReplicationEss replication() {
    return _ess;
  }
}
