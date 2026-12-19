import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';

import 'command_replication_message.dart';

class CommandReplicationMessageCodec {
  CommandReplicationMessageCodec();

  Uint8List toBinary(CommandReplicationMessage message) {
    return BinaryWriterPool.withWriter((writer) {
      message.encode(writer);
      return writer.takeBytes();
    });
  }

  CommandReplicationMessage fromBinary(Uint8List bytes) {
    final r = BinaryReader(bytes);
    return CommandReplicationMessage.decode(r);
  }
}
