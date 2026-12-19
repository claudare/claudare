import 'package:cqrs/cqrs.dart';
import 'package:pro_binary/pro_binary.dart';

/// A message exchanged within one replication session.
sealed class CommandReplicationMessage {
  static const _dependency = 1;
  static const _command = 2;
  static const _advanced = 3;
  const CommandReplicationMessage();

  void encode(BinaryWriter w) {
    switch (this) {
      case CommandReplicationMessageDependency(:final version):
        w.writeUint8(_dependency);
        version.encode(w);
      case CommandReplicationMessageCommand(:final command):
        w.writeUint8(_command);
        command.encode(w);
      case CommandReplicationMessageCommandAdvanced(:final commandId):
        w.writeUint8(_advanced);
        commandId.encode(w);
    }
  }

  factory decode(BinaryReader r) {
    try {
      final type = r.readUint8();
      return switch (type) {
        _dependency => CommandReplicationMessageDependency(
          CommandDependency.decode(r),
        ),
        _command => CommandReplicationMessageCommand(StoredCommand.decode(r)),
        _advanced => CommandReplicationMessageCommandAdvanced(
          CommandId.decode(r),
        ),
        _ => throw FormatException('Unknown type $type'),
      };
    } catch (error, stack) {
      // Binary reads and command validation can reject malformed input.
      if (error is! ArgumentError && error is! StateError) rethrow;
      Error.throwWithStackTrace(
        const FormatException('Invalid replication message'),
        stack,
      );
    }
  }
}

/// Subscribes to missing and future commands using the receiver's history.
class CommandReplicationMessageDependency extends CommandReplicationMessage {
  final CommandDependency version;

  const CommandReplicationMessageDependency(this.version);
}

/// A complete command to replicate.
class CommandReplicationMessageCommand extends CommandReplicationMessage {
  final StoredCommand command;

  const CommandReplicationMessageCommand(this.command);
}

/// Announces a committed command from any source.
class CommandReplicationMessageCommandAdvanced
    extends CommandReplicationMessage {
  final CommandId commandId;

  const CommandReplicationMessageCommandAdvanced(this.commandId);
}
