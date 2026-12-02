part of 'actor.dart';

class ActorJoined extends ActorEvent {
  static String kind = 'actor.joined';

  final PublicKey publicKey;

  new({required this.publicKey});
}

final class ActorJoinedCodec implements EventCodec<ActorJoined> {
  const new();

  @override
  String get kind => ActorJoined.kind;

  @override
  Uint8List toBytes(event) => event.publicKey.bytes;

  @override
  ActorJoined fromBytes(bytes) => ActorJoined(publicKey: PublicKey(bytes));
}
