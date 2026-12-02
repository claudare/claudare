part of 'actor.dart';

class ActorRemoved extends ActorEvent {
  static String kind = 'actor.removed';

  final PublicKey publicKey;

  new({required this.publicKey});
}

final class ActorRemovedCodec implements EventCodec<ActorJoined> {
  const new();

  @override
  String get kind => ActorJoined.kind;

  @override
  Uint8List toBytes(event) => event.publicKey.bytes;

  @override
  ActorJoined fromBytes(bytes) => ActorJoined(publicKey: PublicKey(bytes));
}
