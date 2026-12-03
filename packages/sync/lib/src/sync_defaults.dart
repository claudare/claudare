/// Default timing for synchronization recovery.
abstract final class SyncDefaults {
  /// Delay before retrying blobs a peer was missing.
  static const blobRetryInterval = Duration(seconds: 10);

  /// Time between failed connection attempts and the deadline for each attempt.
  static const reconnectInterval = Duration(seconds: 10);
}
