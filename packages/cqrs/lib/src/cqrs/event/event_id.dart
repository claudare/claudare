import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:pro_binary/pro_binary.dart';

class EventId extends CommandId {
  final int index;

  EventId(super.actor, super.sequence, this.index) {
    if (index < 0) {
      throw FormatException('event index must be non-negative: $index');
    }
  }

  CommandId get commandId => CommandId(actor, sequence);

  @override
  void encode(BinaryWriter w) {
    w.writeVarString(actor);
    w.writeVarUint(sequence);
    w.writeVarUint(index);
  }

  factory decode(BinaryReader r) =>
      EventId(r.readVarString(), r.readVarUint(), r.readVarUint());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other.runtimeType == runtimeType &&
          other is EventId &&
          actor == other.actor &&
          sequence == other.sequence &&
          index == other.index;

  @override
  int get hashCode => Object.hash(actor, sequence, index);

  @override
  String toString() => 'EventId($actor, $sequence, $index)';
}
