import 'package:pro_binary_ext/pro_binary_ext.dart';

import 'blob_replication_message.dart';

/// Encodes and decodes blob replication frames.
class BlobReplicationMessageCodec extends BinaryCodec<BlobReplicationMessage> {
  BlobReplicationMessageCodec()
    : super(
        encode: (message, writer) => message.encode(writer),
        decode: BlobReplicationMessage.decode,
      );
}
