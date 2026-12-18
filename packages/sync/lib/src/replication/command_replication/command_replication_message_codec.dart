import 'dart:typed_data';

import 'package:common/common.dart';

import 'command_replication_message.dart';

/// Encodes and decodes [CommandReplicationMessage]s as UTF-8 JSON.
class CommandReplicationMessageCodec {
  const CommandReplicationMessageCodec();

  Uint8List encode(CommandReplicationMessage message) =>
      JsonConverter.encode(message.toJson());

  CommandReplicationMessage decode(Uint8List bytes) =>
      CommandReplicationMessage.fromJson(JsonConverter.decode<Object?>(bytes));
}
