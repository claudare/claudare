import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:sync/src/actor/command/create_own_actor.dart';
import 'package:sync/src/actor/command/join_actor.dart';
import 'package:sync/src/actor/command/remove_actor.dart';
import 'package:sync/src/actor/event/actor.dart';
import 'package:sync/src/actor/projection/actor_projecition.dart';

class ActorService {
  final CqrsRuntime runtime;
  final LocalIdentity _identity;
  final LiveProjection<ActorIdentityStore, ActorEvent> _live;
  bool _identityCreated = false;

  new({required this.runtime, required this._identity})
    : _live = runtime.liveProjection(ActorProjecition(_identity.publicKey));

  Future<void> stop() {
    return _live.stop();
  }

  // queries

  PublicKey? get localPublicKey => _identity.publicKey;

  /// If false is returned, need to set a name before using [ActorService]
  /// This also starts the service
  Future<bool> isIdentityCreated() async {
    if (_identityCreated) return true;
    // check if local identity is set
    final state = await _live.latest();
    _identityCreated = (await state.getLocal()) != null;
    return _identityCreated;
  }

  Future<PeerIdentity> localIdentity() async {
    final local = await (await _live.latest()).getLocal();
    if (local == null) {
      throw StateError('Local identity not created');
    }
    return local;
  }

  Future<List<PeerIdentity>> peers() async {
    return (await _live.latest()).allPeers();
  }

  // mutations

  Future<void> createIdentity(LocalIdentity identity, String name) async {
    if (_identityCreated) throw StateError('Identity already created');

    await runtime.execute(
      CreateOwnActor(publicKey: identity.publicKey, name: name),
    );
    await _live.latest();
  }

  Future<void> acceptPeer(PublicKey key) async {
    _ensureIdentityCreated();

    if (key == _identity.publicKey) {
      throw StateError('Cannot accept own identity');
    }
    await runtime.execute(JoinActor(publicKey: key));
    await _live.latest();
  }

  Future<void> removePeer(PublicKey key) async {
    _ensureIdentityCreated();

    await runtime.execute(RemoveActor(publicKey: key));
    await _live.latest();
  }

  void _ensureIdentityCreated() {
    if (!_identityCreated) throw StateError('Identity not created');
  }
}
