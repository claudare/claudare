import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:sync/src/actor/service/paths.dart';
import 'package:sync/src/actor/event/actor.dart';

class RemoveActor implements Command {
  final PublicKey publicKey;

  new({required this.publicKey});

  @override
  Future<void> handle(CommandContextApi ctx) async {
    final stream = ctx.stream<ActorEvent>(actorFilter.pattern);

    final found = await stream.scan().any(
      (ev) => (ev is ActorJoined && ev.publicKey == publicKey),
    );
    if (!found) {
      throw CommandException('Actor does not exist');
    }
    stream.append(ActorRemoved(publicKey: publicKey));
  }
}
