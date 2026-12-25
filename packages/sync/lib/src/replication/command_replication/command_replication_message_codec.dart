import 'package:pro_binary_ext/pro_binary_ext.dart';

import 'command_replication_message.dart';

/// Encodes and decodes command replication frames.
class CommandReplicationMessageCodec
    extends BinaryCodec<CommandReplicationMessage> {
  CommandReplicationMessageCodec()
    : super(
        encode: (message, writer) => message.encode(writer),
        decode: CommandReplicationMessage.decode,
      );
}
