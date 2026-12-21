import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';

/// A request or response exchanged within one blob replication session.
sealed class BlobReplicationMessage {
  static const _request = 1;
  static const _data = 2;
  static const _missing = 3;

  final String blobId;

  const BlobReplicationMessage({required this.blobId});

  void encode(BinaryWriter w) {
    final type = switch (this) {
      BlobReplicationMessageRequest() => _request,
      BlobReplicationMessageData() => _data,
      BlobReplicationMessageMissing() => _missing,
    };
    w.writeUint8(type);
    w.writeVarString(blobId);
    if (this case BlobReplicationMessageData(:final bytes)) {
      w.writeVarBytes(bytes);
    }
  }

  /// Rejects malformed messages with [FormatException].
  factory decode(BinaryReader r) {
    try {
      final type = r.readUint8();
      return switch (type) {
        _request => BlobReplicationMessageRequest(blobId: r.readVarString()),
        _data => BlobReplicationMessageData(
          blobId: r.readVarString(),
          bytes: r.readVarBytes(),
        ),
        _missing => BlobReplicationMessageMissing(blobId: r.readVarString()),
        _ => throw FormatException('Unknown blob message type $type'),
      };
    } on RangeError catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const FormatException('Invalid blob replication message'),
        stackTrace,
      );
    }
  }
}

/// Requests complete bytes for [blobId].
class BlobReplicationMessageRequest extends BlobReplicationMessage {
  const BlobReplicationMessageRequest({required super.blobId});
}

/// Carries complete, immutable bytes for [blobId].
class BlobReplicationMessageData extends BlobReplicationMessage {
  final Uint8List bytes;

  BlobReplicationMessageData({required super.blobId, required Uint8List bytes})
    : bytes = Uint8List.fromList(bytes).asUnmodifiableView();
}

/// Reports that the requested [blobId] is absent from the peer.
class BlobReplicationMessageMissing extends BlobReplicationMessage {
  const BlobReplicationMessageMissing({required super.blobId});
}
