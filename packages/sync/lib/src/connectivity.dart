import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:peering/peering.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'peer_connection.dart';
import 'sync_defaults.dart';
import 'connectivity_snapshot.dart';

/// Owns discovery, membership checks, and transport recovery.
///
/// Discovery IDs identify enrolled peers without authenticating them.
class Connectivity {
  final Peering peering;
  final TransportFactory createTransport;
  final Logger logger;
  final TimeProvider timeProvider;
  final Duration reconnectInterval;
  final Timer Function(Duration delay, void Function() callback) timerFactory;

  final _active = <PublicKey, ({Uuid4 id, PeerConnection peer})>{};
  bool _ready = false;
  bool _updating = false;
  Uuid4? _advertised;
  Set<Uuid4> _known = {};

  late final _peers = StreamController<PeerConnection>(
    onCancel: _cancelConsumer,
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
      identical(_active[peer.key]?.peer, peer);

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
        _ready = true;
        await _updateDiscovery();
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
    _ready = false;
    _updating = false;
    _advertised = null;
    _known = {};
    _releasePeers();
    if (candidateConnections != null) _cleanup(candidateConnections.cancel);
    if (transport != null) _cleanup(transport.close);
  }

  void _discover(int generation, CandidateConnection candidate) {
    final key = peering.getPublicKeyFromDiscoveryId(candidate.discoveryId);
    if (!_current(generation) ||
        _peerStreamCancelled ||
        peering.isRemoved ||
        key == null ||
        _active.containsKey(key)) {
      _cleanup(candidate.channel.sink.close);
      return;
    }
    final peer = PeerConnection(key, candidate.channel);
    _active[key] = (id: candidate.discoveryId, peer: peer);
    unawaited(
      peer.channel.sink.done.then<void>(
        (_) => _lost(peer),
        onError: (Object error, StackTrace stack) {
          if (!isCurrent(peer)) return;
          logger.warning(
            'Peer channel failed (${error.runtimeType})',
            null,
            stack,
          );
          _lost(peer);
        },
      ),
    );
    _peers.add(peer);
    _publish();
    unawaited(_updateDiscovery());
  }

  void _lost(PeerConnection peer) {
    if (!isCurrent(peer)) return;
    _active.remove(peer.key);
    _publish();
    unawaited(_updateDiscovery());
  }

  void _releasePeers() {
    for (final entry in _active.values) {
      _cleanup(entry.peer.channel.sink.close);
    }
    _active.clear();
  }

  void _cancelConsumer() {
    _peerStreamCancelled = true;
    if (_closed) return;
    _releasePeers();
    _publish();
    unawaited(_updateDiscovery());
  }

  // Recompute after each asynchronous change, including during startup.
  Future<void> _updateDiscovery() async {
    if (!_ready || _updating) return;
    _updating = true;
    final generation = _generation;
    final transport = _transport!;
    try {
      while (_current(generation) && !peering.isRemoved) {
        if (_peerStreamCancelled) {
          if (_advertised != null) {
            _advertised = null;
            _known = {};
            await transport.disableDiscovery();
          }
          return;
        }
        final own = peering.ownData.discoveryId;
        final ids = {
          for (final peer in peering.activePeers)
            if (!_active.containsKey(peer.publicKey) &&
                peering.getPublicKeyFromDiscoveryId(peer.discoveryId) ==
                    peer.publicKey)
              peer.discoveryId,
        };
        if (_advertised == own &&
            ids.length == _known.length &&
            _known.containsAll(ids)) {
          return;
        }
        _known = ids;
        _advertised = own;
        await transport.enableDiscovery(own, ids.toList());
      }
    } on Exception {
      _recover(generation);
    } finally {
      if (_current(generation)) _updating = false;
    }
  }

  void _peeringChanged() {
    if (_closed) return;
    final removed = peering.isRemoved;
    if (!removed && _transportConfig == peering.proxyConfig) {
      for (final entry in _active.values.toList()) {
        if (peering.getPublicKeyFromDiscoveryId(entry.id) != entry.peer.key) {
          _active.remove(entry.peer.key);
          _cleanup(entry.peer.channel.sink.close);
          _publish();
        }
      }
      unawaited(_updateDiscovery());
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
