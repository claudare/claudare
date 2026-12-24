import 'dart:typed_data';

import 'package:stream_channel/stream_channel.dart';

/// Returns null while no transport is configured.
typedef TransportFactory = Transport? Function();

/// A provisional channel to a peer whose identity is still unknown.
///
/// Each channel event carries one whole protocol record in order.
/// Close the sink to retire the connection.
class CandidateConnection {
  final StreamChannel<Uint8List> channel;

  new(this.channel);

  @override
  bool operator ==(Object other) =>
      other is CandidateConnection && identical(channel, other.channel);

  @override
  int get hashCode => channel.hashCode;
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
  /// Repeated calls are safe.
  Future<void> enableDiscovery();

  /// Stops discovery and leaves existing channels open.
  /// Repeated calls are safe.
  Future<void> disableDiscovery();

  /// Completes on shutdown or fails on a fatal transport error.
  Future<void> get done;

  /// Completes when the transport is ready. Discovery is initially off.
  /// A closed transport cannot be restarted.
  Future<void> start();

  /// Stops discovery and closes all channels. Repeated calls are safe.
  Future<void> close();
}
