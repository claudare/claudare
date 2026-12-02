part of 'actor.dart';

class ActorCreated extends ActorEvent {
  static String kind = 'actor.created';

  final PublicKey publicKey;
  final String name;

  new({required this.publicKey, required this.name});
}

final class ActorCreatedCodec implements EventCodec<ActorCreated> {
  const new();

  @override
  String get kind => ActorCreated.kind;

  @override
  // TODO
  Uint8List toBytes(event) => Uint8List(0);

  @override
  // TODO
  ActorCreated fromBytes(bytes) =>
      ActorCreated(publicKey: PublicKey(Uint8List(0)), name: "TODO");
}
