import 'package:pro_binary/pro_binary.dart';

/// Identifies a command by its actor and sequence.
class CommandId {
  final String actor;
  final int sequence;
  const CommandId(this.actor, this.sequence);

  void encode(BinaryWriter w) {
    w.writeVarString(actor);
    w.writeVarUint(sequence);
  }

  factory decode(BinaryReader r) =>
      CommandId(r.readVarString(), r.readVarUint());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other.runtimeType == runtimeType &&
          other is CommandId &&
          actor == other.actor &&
          sequence == other.sequence;

  @override
  int get hashCode => Object.hash(actor, sequence);

  @override
  String toString() => 'CommandId($actor, $sequence)';
}
