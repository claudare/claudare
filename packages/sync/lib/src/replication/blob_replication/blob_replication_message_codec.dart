import 'dart:typed_data';

import 'package:common/common.dart';

import 'blob_replication_message.dart';

/// Encodes and decodes [BlobReplicationMessage]s as UTF-8 JSON.
class BlobReplicationMessageCodec {
  const BlobReplicationMessageCodec();

  Uint8List encode(BlobReplicationMessage message) =>
      JsonConverter.encode(message.toJson());

  BlobReplicationMessage decode(Uint8List bytes) =>
      BlobReplicationMessage.fromJson(JsonConverter.decode<Object?>(bytes));
}
