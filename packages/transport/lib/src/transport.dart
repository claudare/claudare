import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';

/// Returns null while no transport is configured.
typedef TransportFactory = Transport? Function();

/// A provisional channel identified by the remote peer's discovery ID.
///
/// Each channel event carries one whole protocol record in order.
/// Close the sink to retire the connection.
class CandidateConnection {
  final Uuid4 discoveryId;
  final StreamChannel<Uint8List> channel;

  new(this.discoveryId, this.channel);

  @override
  bool operator ==(Object other) =>
      other is CandidateConnection &&
      identical(channel, other.channel) &&
      discoveryId == other.discoveryId;

  @override
  int get hashCode => Object.hashAll([discoveryId.hashCode, channel.hashCode]);
}

/// A BLE, LAN, or proxy transport configured for a single application.
///
/// Each transport owns its discovery, retries, and link-level flow control.
/// Discovery uses fixed app service UUIDs on BLE, an app-scoped DNS-SD
/// advertisement on LAN, and rendezvous on the proxy.
///
/// BLE fragments records into GATT frames. LAN and relay preserve record
/// boundaries over WebSocket.
///
/// Currently, only proxy is implemented.
abstract interface class Transport {
  Stream<CandidateConnection> get candidateConnections;

  /// Enables advertising, search, and automatic dialing.
  /// Advertises [ownDiscoveryId] and dials peers in [peerDiscoveryIds].
  /// Repeated calls replace the peer filter. The local ID stays fixed for
  /// the lifetime of this transport.
  Future<void> enableDiscovery(
    Uuid4 ownDiscoveryId,
    List<Uuid4> peerDiscoveryIds,
  );

  /// Stops discovery and leaves existing channels open.
  /// Repeated calls are safe.
  Future<void> disableDiscovery();

  /// Completes on shutdown or fails on a fatal transport error.
  Future<void> get done;

  /// Completes when the transport is ready. Discovery is initially off.
  /// A closed transport cannot be restarted.
  Future<void> start();

  /// Stops discovery and closes all channels. Repeated calls are safe.
  /// Restart requires a new transport.
  Future<void> close();
}
