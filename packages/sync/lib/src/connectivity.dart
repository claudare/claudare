import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'connectivity_message.dart';
import 'peer_connection.dart';
import 'sync_defaults.dart';
import 'connectivity_snapshot.dart';

/// Owns discovery, membership checks, peer liveness and transport recovery.
///
/// Discovery IDs identify enrolled peers without authenticating them.
class Connectivity {
  /// Time between peer keepalive messages.
  static const keepaliveInterval = Duration(seconds: 30);
  static const inactivityTimeout = Duration(seconds: 90);

  final Peering peering;
  final TransportFactory createTransport;
  final Logger logger;
  final TimeProvider timeProvider;
  final Duration reconnectInterval;
  final Timer Function(Duration delay, void Function() callback) timerFactory;

  final _active = <PublicKey, _Link>{};

  // can this be non-nullable?
  Uuid4? get _ownDiscoveryId =>
      peering.isRemoved ? null : peering.ownData.discoveryId;
  // can this be just a getter also?
  Set<Uuid4> _known = {};

  late final _peers = StreamController<PeerConnection>(
    onCancel: () => _peerStreamCancelled = true,
  );
  bool _peerStreamCancelled = false;
  final _changes = StreamController<ConnectivitySnapshot>.broadcast();
  ConnectivitySnapshot _snapshot = ConnectivitySnapshot(
    connection: ConnectionState.idle,
  );
  Transport? _transport;
  StreamSubscription<CandidateConnection>? _candidateConnectionStream;
  StreamSubscription<PublicKey>? _peeringChanges;

  ProxyTransportConfig? _transportConfig;

  Timer? _reconnect;
  int _generation = 0;
  bool _started = false;
  bool _closed = false;

  Connectivity({
    required this.peering,
    required this.createTransport,
    required this.logger,
    required this.timeProvider,
    this.reconnectInterval = SyncDefaults.reconnectInterval,
    this.timerFactory = Timer.new,
  }) {
    if (reconnectInterval <= Duration.zero) {
      throw ArgumentError.value(
        reconnectInterval,
        'reconnectInterval',
        'Must be positive',
      );
    }
  }

  /// Single consumer of admitted channels. Subscribe before [start].
  Stream<PeerConnection> get peerConnectionStream => _peers.stream;

  /// A queued connection may have closed or been replaced before delivery.
  bool isCurrent(PeerConnection peer) =>
      identical(_active[peer.key]?.payload?.channel, peer.channel);

  /// Current diagnostics, available before subscribing to [changes].
  ConnectivitySnapshot get snapshot => _snapshot;

  /// Subsequent diagnostic snapshots. Closes with [Connectivity].
  Stream<ConnectivitySnapshot> get changes => _changes.stream;

  /// Records a sanitized failure description in the shared diagnostics.
  void reportFailure(String description) => _publish(failure: description);

  void _publish({ConnectionState? connection, String? failure}) {
    if (_changes.isClosed ||
        (_closed && connection != ConnectionState.closed)) {
      return;
    }
    _snapshot = ConnectivitySnapshot(
      connection: connection ?? _snapshot.connection,
      activePeers: _active.keys,
      lastFailure: failure ?? _snapshot.lastFailure,
      lastFailureAt: failure == null
          ? _snapshot.lastFailureAt
          : timeProvider.now().toUtc(),
    );
    _changes.add(_snapshot);
  }

  /// Starts discovery and transports once.
  /// Throws [StateError] if already started or closed.
  void start() {
    if (_started || _closed) {
      throw StateError('Connectivity cannot be started again');
    }
    _started = true;
    _peeringChanges = peering.changes.listen((_) {
      // Let snapshot listeners forward the removal before retiring the peer.
      scheduleMicrotask(_peeringChanged);
    });
    unawaited(_connect());
  }

  /// Initiates cleanup without waiting for the transport to finish closing.
  /// Repeated calls are safe. Restart requires a new instance.
  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _generation++;
      _reconnect?.cancel();
      _reconnect = null;
      if (_peeringChanges != null) _cleanup(_peeringChanges!.cancel);
      _retireTransport();
      _publish(connection: ConnectionState.closed);
      unawaited(_peers.close());
      unawaited(_changes.close());
    }
    return Future<void>.value();
  }

  bool _current(int generation) => !_closed && generation == _generation;

  Future<void> _connect() async {
    final generation = ++_generation;
    _transportConfig = peering.proxyConfig;
    try {
      final transport = peering.isRemoved ? null : createTransport();
      if (transport == null) {
        _publish(connection: ConnectionState.idle);
        return;
      }
      _publish(
        connection: _snapshot.connection == ConnectionState.reconnecting
            ? ConnectionState.reconnecting
            : ConnectionState.connecting,
      );
      _scheduleRetry(attemptGeneration: generation);
      _transport = transport;

      unawaited(
        transport.done.then<void>(
          (_) => _recover(generation),
          onError: (Object error, StackTrace stack) => _recover(generation),
        ),
      );
      _candidateConnectionStream = transport.candidateConnections.listen(
        (candidate) => _discover(generation, candidate),
        onError: (Object error, StackTrace stack) {
          if (_current(generation)) {
            logger.warning(
              'Peer discovery failed (${error.runtimeType})',
              null,
              stack,
            );
          }
          _recover(generation);
        },
        onDone: () => _recover(generation),
      );
      await transport.start();
      if (_current(generation)) {
        do {
          _known = _peerIds();
          await transport.enableDiscovery(_ownDiscoveryId!, _known.toList());
        } while (_current(generation) && _idsChanged());
      }
      // Startup may complete after recovery or shutdown already closed it.
      if (!_current(generation)) {
        _cleanup(transport.close);
      } else {
        _reconnect?.cancel();
        _reconnect = null;
        _publish(connection: ConnectionState.connected);
      }
    } catch (error, stack) {
      if (_current(generation)) {
        logger.warning(
          'Starting sync transport failed (${error.runtimeType})',
          null,
          stack,
        );
      }
      _recover(generation);
    }
  }

  void _recover(int generation) {
    if (!_current(generation)) return;
    _generation++;
    logger.warning('Transport ended; scheduling reconnect');
    _retireTransport();
    _publish(
      connection: ConnectionState.reconnecting,
      failure: 'Sync transport ended; scheduling reconnect',
    );
    _scheduleRetry();
  }

  void _scheduleRetry({int? attemptGeneration}) {
    if (_reconnect != null) return;
    late final Timer timer;
    timer = timerFactory(reconnectInterval, () {
      if (!identical(_reconnect, timer)) return;
      _reconnect = null;
      if (_closed) return;
      if (attemptGeneration != null && _current(attemptGeneration)) {
        _generation++;
        logger.warning('Sync connection attempt timed out');
        _retireTransport();
        _publish(
          connection: ConnectionState.reconnecting,
          failure: 'Sync connection attempt timed out',
        );
      }
      unawaited(_connect());
    });
    _reconnect = timer;
  }

  void _retireTransport() {
    final candidateConnections = _candidateConnectionStream;
    final transport = _transport;
    _candidateConnectionStream = null;
    _transport = null;
    for (final link in _active.values.toList()) {
      _retire(link);
    }
    if (candidateConnections != null) _cleanup(candidateConnections.cancel);
    if (transport != null) _cleanup(transport.close);
  }

  void _discover(int generation, CandidateConnection candidate) {
    if (!_current(generation)) {
      _cleanup(candidate.channel.sink.close);
      return;
    }

    final peerPublicKey = peering.getPublicKeyFromDiscoveryId(
      candidate.discoveryId,
    );
    if (peerPublicKey == null || peering.isRemoved) {
      _cleanup(candidate.channel.sink.close);
      return;
    }
    final previous = _active[peerPublicKey];
    if (previous != null) _retire(previous);
    final link = _Link(peerPublicKey, candidate.discoveryId, candidate.channel);
    _active[peerPublicKey] = link;
    void failed(Object error, StackTrace stack) {
      if (link.closed) return;
      logger.warning('Peer channel failed (${error.runtimeType})', null, stack);
      _retire(link);
    }

    link.subscription = link.wire.stream.listen(
      (bytes) {
        if (link.closed || !_current(generation)) return;
        final ConnectivityMessage message;
        try {
          message = ConnectivityMessage.codec.fromBinary(bytes);
        } on FormatException {
          return _retire(link);
        } on RangeError {
          return _retire(link);
        }
        _receive(link, message);
      },
      onDone: () => _retire(link),
      onError: failed,
    );
    unawaited(
      link.wire.sink.done.then<void>((_) => _retire(link), onError: failed),
    );

    _refreshExpiry(link);
    _keepalive(link);
    // A single-subscription stream cannot acquire another consumer.
    // Keep tracking liveness without buffering data for abandoned channels.
    if (!_peerStreamCancelled) {
      final payload = link.payload = VirtualChannelController(
        (data) => _send(link, ConnectivityMessageData(data: data)),
        () => _retire(link),
      );
      _peers.add(PeerConnection(peerPublicKey, payload.channel));
    }
    _publish();
  }

  void _receive(_Link link, ConnectivityMessage message) {
    switch (message) {
      case ConnectivityMessageData(:final data):
        link.payload?.receive(data);
        if (link.closed) return;
      case ConnectivityMessageKeepalive():
        break;
    }
    _refreshExpiry(link);
  }

  void _refreshExpiry(_Link link) {
    link.expiry?.cancel();
    link.expiry = timerFactory(inactivityTimeout, () => _retire(link));
  }

  void _send(_Link link, ConnectivityMessage message) {
    if (link.closed) return;
    try {
      link.wire.sink.add(ConnectivityMessage.codec.toBinary(message));
    } on Exception {
      _retire(link);
    }
  }

  void _keepalive(_Link link) {
    link.keepalive = timerFactory(keepaliveInterval, () {
      if (link.closed) return;
      _send(link, const ConnectivityMessageKeepalive());
      if (!link.closed) _keepalive(link);
    });
  }

  Set<Uuid4> _peerIds() =>
      peering.activePeers.map((peer) => peer.discoveryId).toSet();

  bool _idsChanged() {
    final ids = _peerIds();
    return ids.length != _known.length || !_known.containsAll(ids);
  }

  Future<void> _updateDiscovery(Transport transport, int generation) async {
    _known = _peerIds();
    try {
      await transport.enableDiscovery(_ownDiscoveryId!, _known.toList());
    } on Exception {
      _recover(generation);
    }
  }

  void _peeringChanged() {
    if (_closed) return;
    for (final entry in _active.entries.toList()) {
      if (peering.getPublicKeyFromDiscoveryId(entry.value.discoveryId) !=
          entry.key) {
        _retire(entry.value);
      }
    }
    final removed = peering.isRemoved;
    if (!removed &&
        _transportConfig == peering.proxyConfig &&
        _ownDiscoveryId == peering.ownData.discoveryId) {
      if (_snapshot.connection == ConnectionState.connected && _idsChanged()) {
        unawaited(_updateDiscovery(_transport!, _generation));
      }
      return;
    }

    _generation++;
    _reconnect?.cancel();
    _reconnect = null;
    _retireTransport();
    if (removed) {
      _publish(connection: ConnectionState.idle);
    } else {
      unawaited(_connect());
    }
  }

  void _retire(_Link link) {
    if (link.closed) return;
    link.closed = true;
    link.expiry?.cancel();
    link.keepalive?.cancel();
    if (identical(_active[link.key], link)) {
      _active.remove(link.key);
      _publish();
    }
    link.payload?.close();
    _cleanup(link.subscription.cancel);
    _cleanup(link.wire.sink.close);
  }

  void _cleanup(Future<void> Function() operation) {
    unawaited(
      Future<void>.sync(operation).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          logger.error('Sync cleanup failed');
        },
      ),
    );
  }
}

class _Link {
  final StreamChannel<Uint8List> wire;
  late final StreamSubscription<Uint8List> subscription;
  final PublicKey key;
  final Uuid4 discoveryId;
  VirtualChannelController? payload;
  Timer? expiry;
  Timer? keepalive;
  bool closed = false;

  _Link(this.key, this.discoveryId, this.wire);
}
