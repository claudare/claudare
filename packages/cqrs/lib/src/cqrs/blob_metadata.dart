import 'package:pro_binary/pro_binary.dart';

/// Metadata assigned to the blob. Currently, it is just an Id.
/// The whole metadata is replicated.
sealed class BlobMetadata {
  final String blobId;

  const BlobMetadata({required this.blobId});

  void encode(BinaryWriter w) {
    w.writeBool(this is BlobDeleted);
    w.writeVarString(blobId);
  }

  factory decode(BinaryReader r) => r.readBool()
      ? BlobDeleted(blobId: r.readVarString())
      : BlobCreated(blobId: r.readVarString());
}

/// It would be possible to store per-blob encryption key here. Or blob size
/// or hash.
class BlobCreated extends BlobMetadata {
  const new({required super.blobId});

  @override
  String toString() => 'BlobCreated(blobId = $blobId)';
}

class BlobDeleted extends BlobMetadata {
  const new({required super.blobId});

  @override
  String toString() => 'BlobDeleted(blobId = $blobId)';
}
