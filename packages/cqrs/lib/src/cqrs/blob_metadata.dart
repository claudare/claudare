/// Metadata assigned to the blob. Currently, it is just an Id.
/// The whole metadata is replicated.
sealed class BlobMetadata {
  final String blobId;

  const BlobMetadata({required this.blobId});

  Map<String, dynamic> toJson() => {
    'blobId': blobId,
    'deleted': this is BlobDeleted,
  };

  factory BlobMetadata.fromJson(Map<String, dynamic> json) =>
      json['deleted'] as bool
      ? BlobDeleted(blobId: json['blobId'] as String)
      : BlobCreated(blobId: json['blobId'] as String);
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
