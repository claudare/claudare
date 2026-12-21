/// Connection state of a coordinator's transport, not replication progress.
/// Idle includes a started coordinator with no transport.
/// Reconnecting includes retry attempts after a transport failure.
enum SyncConnectionState { idle, connecting, connected, reconnecting, closed }

/// Current transport state and admitted peers.
class SyncSnapshot {
  final SyncConnectionState connection;

  /// Admitted actors with an open peer connection, listed once.
  final List<String> activePeers;
  final String? lastFailure;

  /// Time of [lastFailure], retained until another failure occurs.
  final DateTime? lastFailureAt;

  SyncSnapshot({
    required this.connection,
    Iterable<String> activePeers = const [],
    this.lastFailure,
    this.lastFailureAt,
  }) : activePeers = List.unmodifiable(activePeers);
}
