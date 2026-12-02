import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:sync/src/actor/service/paths.dart';
import 'package:sync/src/actor/event/actor.dart';

class ActorProjecition implements Projection<PeerModel, ActorEvent> {
  final PublicKey _localKey;

  @override
  String get name => 'actor';

  @override
  LogFilter get filter => actorFilter;

  new(this._localKey);

  @override
  FutureOr<ProjectionLoad<PeerModel>> load() =>
      ProjectionLoad.initial(PeerModel._(_localKey));

  @override
  FutureOr<void> apply(PeerModel model, EventEnvelope<ActorEvent> envelope) {
    final occuredAt = envelope.occuredAt;

    switch (envelope.event) {
      case ActorCreated(:final publicKey, :final name):
        model._all[publicKey] = PeerIdentity(
          publicKey: publicKey,
          name: name,
          joinedAt: DateTime(0),
        );
      case ActorJoined(:final publicKey):
        model._all[publicKey]!._joinedAt = occuredAt;
      case ActorRemoved(:final publicKey):
        model._all.remove(publicKey);
    }
  }

  @override
  FutureOr<void> onStreamDeleted(PeerModel model, StreamDeletion deletion) {
    // TODO: this is DoS or a fatal fuckup waiting to happen.
    // the deletions need to be somehow configurable...
    throw StateError('stream is not deletable');
  }
}

class PeerModel implements ActorIdentityStore {
  final PublicKey _localKey;
  final Map<PublicKey, PeerIdentity> _all = {};

  new _(this._localKey);

  @override
  Future<PeerIdentity?> getLocal() async {
    final value = _all[_localKey];
    return value;
  }

  @override
  Future<List<PeerIdentity>> allPeers() async {
    return _all.values
        .where((i) => i.publicKey != _localKey)
        .toList(growable: false);
  }

  @override
  Future<PeerIdentity?> getPeer(PublicKey publicKey) async {
    return _all[publicKey];
  }
}

class PeerIdentity {
  /// [PublicKey] is the peer device identity.
  /// For now there is no verification or encryption. However, it will be an
  /// actual cryptographic public key.
  final PublicKey publicKey;
  // ignore: prefer_final_fields
  String _name;
  DateTime _joinedAt;

  PeerIdentity({
    required this.publicKey,
    required this._name,
    required this._joinedAt,
  });

  String get name => _name;
  DateTime get joinedAt => _joinedAt;
}

/// A centralized place to read peers identities and informations.
abstract interface class ActorIdentityStore {
  /// Gets own Identity... If everything started up correctly, it will exist.
  Future<PeerIdentity?> getLocal();

  /// Get a list of all peer identities. Self is excluded
  Future<List<PeerIdentity>> allPeers();

  /// Gets the peer with [publicKey], or null if it is unknown.
  Future<PeerIdentity?> getPeer(PublicKey publicKey);
}
