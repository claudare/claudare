import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:sync/src/actor/service/paths.dart';
import 'package:sync/src/actor/event/actor.dart';

class CreateOwnActor implements Command {
  final PublicKey publicKey;
  final String name;

  new({required this.publicKey, required this.name});

  @override
  Future<void> handle(CommandContextApi ctx) async {
    final stream = ctx.stream<ActorEvent>(actorFilter.pattern);

    // TODO: this would mean that identity can only be created when no events
    // are present. But what about a usecase where its a backup restore?

    await stream.mustNotExist();

    stream.append(ActorCreated(publicKey: publicKey, name: name));
  }
}
