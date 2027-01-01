import 'package:claudare_crypto/crypto.dart';

/// Transport state, independent of replication progress.
/// Idle includes running connectivity with no enabled transport.
/// Reconnecting includes retry attempts after a transport failure.
enum ConnectionState { idle, connecting, connected, reconnecting, closed }

/// Current transport state and admitted peers.
class ConnectivitySnapshot {
  final ConnectionState connection;

  /// Enrolled peers with an open connection at the time of this snapshot.
  final Set<PublicKey> activePeers;
  final String? lastFailure;

  /// Time of [lastFailure], retained until another failure occurs.
  final DateTime? lastFailureAt;

  ConnectivitySnapshot({
    required this.connection,
    Iterable<PublicKey> activePeers = const <PublicKey>{},
    this.lastFailure,
    this.lastFailureAt,
  }) : activePeers = Set.unmodifiable(activePeers);
}
