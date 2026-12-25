import 'package:claudare_crypto/crypto.dart';

/// Transport state, independent of replication progress.
/// Idle includes running connectivity with no enabled transport.
/// Reconnecting includes retry attempts after a transport failure.
enum ConnectionState { idle, connecting, connected, reconnecting, closed }

/// Current transport state and admitted peers.
class ConnectivitySnapshot {
  final ConnectionState connection;

  /// Admitted actors with an open peer connection, listed once.
  final List<PublicKey> activePeers;
  final String? lastFailure;

  /// Time of [lastFailure], retained until another failure occurs.
  final DateTime? lastFailureAt;

  ConnectivitySnapshot({
    required this.connection,
    Iterable<PublicKey> activePeers = const [],
    this.lastFailure,
    this.lastFailureAt,
  }) : activePeers = List.unmodifiable(activePeers);
}
