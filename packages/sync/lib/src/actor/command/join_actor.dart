import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:sync/src/actor/event/actor.dart';
import 'package:sync/src/actor/service/paths.dart';

class JoinActor implements Command {
  final PublicKey publicKey;

  new({required this.publicKey});

  @override
  Future<void> handle(CommandContextApi ctx) async {
    final stream = ctx.stream<ActorEvent>(actorFilter.pattern);

    final alreadyJoined = await stream.scan().any(
      (e) => e is ActorJoined && e.publicKey == publicKey,
    );
    if (alreadyJoined) {
      throw CommandException('Actor already joined');
    }

    stream.append(ActorJoined(publicKey: publicKey));
  }
}
