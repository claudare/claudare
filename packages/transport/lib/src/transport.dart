import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';

/// Returns null while no transport is configured.
typedef TransportFactory = Transport? Function();

/// An established bidirectional connection awaiting peer identification.
///
/// Each event carries one whole binary record in order. Closing the sink
/// or cancelling the subscription terminates both endpoints. The transport
/// detects connection loss and completes the stream and sink.done.
class CandidateConnection {
  /// The ID dialed by the initiator. Null for incoming connections.
  final Uuid4? peerDiscoveryId;
  final StreamChannel<Uint8List> channel;

  bool get isInitiator => peerDiscoveryId != null;

  new(this.channel, {this.peerDiscoveryId});

  @override
  bool operator ==(Object other) =>
      other is CandidateConnection &&
      identical(channel, other.channel) &&
      peerDiscoveryId == other.peerDiscoveryId;

  @override
  int get hashCode =>
      Object.hashAll([peerDiscoveryId.hashCode, channel.hashCode]);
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
  /// Advertises [ownDiscoveryId] and dials [peerDiscoveryIds] when found.
  /// Forwards all incoming connections to [candidateConnections].
  /// Repeated calls replace both the advertisement and dialing filter.
  /// Existing channels survive changes. Several endpoints may advertise
  /// the same ID.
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
