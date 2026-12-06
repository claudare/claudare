import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';

import 'replication/blob_replication/blob_replication_message_codec.dart';
import 'replication/blob_replication/blob_replicator.dart';
import 'replication/command_replication/command_replication_message_codec.dart';
import 'replication/command_replication/command_replicator.dart';
import 'sync_defaults.dart';
import 'sync_snapshot.dart';

const _commandsProtocol = 'commands';

typedef TransportFactory = Transport Function();

/// Owns background transport and replication lifetimes.
///
/// Checks current trust when each session starts. Removal leaves active sessions open.
/// Protocol failures restart replication on the same peer connection after
/// [reconnectInterval]. Injected stores remain open.
class SyncCoordinator {
  final EventStore eventStore;

  /// Enables downloading and serving bytes. Without storage, replies missing.
  final BlobStore? blobStore;
  final Peering peering;
  final TransportFactory createTransport;
  final Logger logger;
  final TimeProvider timeProvider;
  final Duration reconnectInterval;
  final Timer Function(Duration delay, void Function() callback) timerFactory;

  final Map<String, _PeerSession> _sessions = {};
  final _changes = StreamController<SyncSnapshot>.broadcast();
  SyncSnapshot _snapshot = SyncSnapshot(connection: SyncConnectionState.idle);
  Transport? _transport;
  StreamSubscription<PeerTransport>? _discovery;
  Timer? _reconnect;
  int _generation = 0;
  int _sessionNumber = 0;
  bool _started = false;
  bool _closed = false;

  SyncCoordinator({
    required this.eventStore,
    this.blobStore,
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

  /// Current diagnostics, available before subscribing to [changes].
  SyncSnapshot get snapshot => _snapshot;

  /// Subsequent diagnostic snapshots. Closes when the coordinator closes.
  Stream<SyncSnapshot> get changes => _changes.stream;

  void _publish({SyncConnectionState? connection, String? failure}) {
    if (_changes.isClosed ||
        (_closed && connection != SyncConnectionState.closed)) {
      return;
    }
    _snapshot = SyncSnapshot(
      connection: connection ?? _snapshot.connection,
      activePeers: _sessions.values
          .where(
            (session) =>
                !session.closed &&
                (session.commandRunning || session.blobRunning),
          )
          .map((session) => session.peer.actor),
      lastFailure: failure ?? _snapshot.lastFailure,
      lastFailureAt: failure == null
          ? _snapshot.lastFailureAt
          : timeProvider.now().toUtc(),
    );
    _changes.add(_snapshot);
  }

  /// Starts background discovery, replication, and transport recovery once.
  void start() {
    if (_started || _closed) {
      throw StateError('SyncCoordinator cannot be started again');
    }
    _started = true;
    unawaited(_connect());
  }

  /// Initiates cleanup without waiting for transport or store operations.
  /// Repeated calls are safe. Restart requires a new coordinator.
  Future<void> close() {
    if (!_closed) {
      _closed = true;
      _generation++;
      _reconnect?.cancel();
      _reconnect = null;
      _retireTransport();
      _publish(connection: SyncConnectionState.closed);
      unawaited(_changes.close());
    }
    return Future<void>.value();
  }

  bool _current(int generation) => !_closed && generation == _generation;

  Future<void> _connect() async {
    final generation = ++_generation;
    _publish(
      connection: _snapshot.connection == SyncConnectionState.reconnecting
          ? SyncConnectionState.reconnecting
          : SyncConnectionState.connecting,
    );
    _scheduleRetry(attemptGeneration: generation);
    try {
      final transport = createTransport();
      _transport = transport;
      _discovery = transport.peerTransports.listen(
        (peer) => _discover(generation, peer),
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
      // Startup may complete after recovery or shutdown already closed it.
      if (!_current(generation)) {
        _cleanup(transport.close);
      } else {
        _reconnect?.cancel();
        _reconnect = null;
        _publish(connection: SyncConnectionState.connected);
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
    logger.warning('Sync transport ended; scheduling reconnect');
    _retireTransport();
    _publish(
      connection: SyncConnectionState.reconnecting,
      failure: 'Sync transport ended; scheduling reconnect',
    );
    _scheduleRetry();
  }

  void _scheduleRetry({int? attemptGeneration}) {
    _reconnect ??= timerFactory(reconnectInterval, () {
      _reconnect = null;
      if (_closed) return;
      if (attemptGeneration != null && _current(attemptGeneration)) {
        _generation++;
        logger.warning('Sync connection attempt timed out');
        _retireTransport();
        _publish(
          connection: SyncConnectionState.reconnecting,
          failure: 'Sync connection attempt timed out',
        );
      }
      unawaited(_connect());
    });
  }

  void _retireTransport() {
    final discovery = _discovery;
    final transport = _transport;
    _discovery = null;
    _transport = null;
    for (final session in _sessions.values.toList()) {
      _retireSession(session);
    }
    if (discovery != null) _cleanup(discovery.cancel);
    if (transport != null) _cleanup(transport.close);
  }

  bool _admitted(int generation, _PeerSession session) =>
      _current(generation) &&
      !session.closed &&
      identical(_sessions[session.peer.actor], session);

  void _discover(int generation, PeerTransport peer) {
    if (!_current(generation)) {
      _cleanup(peer.channel.sink.close);
      return;
    }
    final previous = _sessions[peer.actor];
    if (previous != null) _retireSession(previous);
    final session = _PeerSession(peer, ++_sessionNumber);
    logger.debug('Peer session ${session.number} checking local membership');
    _sessions[peer.actor] = session;
    unawaited(_admit(generation, session));
  }

  Future<void> _admit(int generation, _PeerSession session) async {
    try {
      // Buffer messages while checking membership, but observe closure now.
      session.messages = session.peer.channel.stream.listen(
        (message) {
          if (!session.closed) session.incoming.add(message);
        },
        onError: (Object error, StackTrace stack) {
          logger.error(
            'Peer session ${session.number} read failed (${error.runtimeType})',
            null,
            stack,
          );
          if (_admitted(generation, session)) {
            _publish(failure: 'Sync peer channel failed');
          }
          _retireSession(session);
        },
        onDone: () => _retireSession(session),
      );
      unawaited(
        session.peer.channel.sink.done.then<void>(
          (_) => _retireSession(session),
          onError: (Object error, StackTrace stack) {
            logger.error(
              'Peer session ${session.number} write failed (${error.runtimeType})',
              null,
              stack,
            );
            if (_admitted(generation, session)) {
              _publish(failure: 'Sync peer channel failed');
            }
            _retireSession(session);
          },
        ),
      );
      final membership = await peering.membership;
      final peer = PublicKey.fromString(session.peer.actor);
      if (!_admitted(generation, session)) return;
      final record = membership.getPeer(peer);
      final rejection = switch (record) {
        null => 'unknown device $peer',
        PeerData(removed: true) => 'removed device',
        PeerData(accepted: false) => 'device has no local trust',
        _ when membership.ownPeer()?.actor == peer => 'local device',
        _ => null,
      };
      if (rejection != null) {
        logger.debug('Peer session ${session.number} rejected: $rejection');
        _retireSession(session);
        return;
      }
      logger.debug('Peer session ${session.number} admitted');
      final multiplexer = session.multiplexer = PeerMultiplexer(
        StreamChannel<String>(
          session.incoming.stream,
          session.peer.channel.sink,
        ),
      );
      session.commandSessions = multiplexer
          .sessions(_commandsProtocol)
          .listen((channel) => _commandSession(generation, session, channel));
      session.blobSessions = multiplexer
          .sessions('blobs')
          .listen((channel) => _blobSession(generation, session, channel));
    } catch (error, stack) {
      logger.error(
        'Peer session ${session.number} admission failed (${error.runtimeType})',
        null,
        stack,
      );
      if (_admitted(generation, session)) {
        _publish(failure: 'Sync peer admission failed');
      }
      _retireSession(session);
    }
  }

  void _commandSession(
    int generation,
    _PeerSession session,
    StreamChannel<String> channel,
  ) {
    if (!_admitted(generation, session) ||
        !identical(session.multiplexer!.channel(_commandsProtocol), channel)) {
      return;
    }
    final previous = session.commandReplicator;
    if (previous != null) _cleanup(previous.close);
    session.commandRunning = false;
    session.commandRestartTimer?.cancel();
    void start() {
      if (!_admitted(generation, session) ||
          !identical(
            session.multiplexer!.channel(_commandsProtocol),
            channel,
          )) {
        return;
      }
      session.commandRestartTimer = null;
      _startCommandReplication(generation, session, channel);
    }

    if (previous == null) {
      start();
    } else {
      session.commandRestartTimer = timerFactory(reconnectInterval, start);
      logger.debug(
        'Peer session ${session.number} restarting command replication in $reconnectInterval',
      );
      _publish();
    }
  }

  void _startCommandReplication(
    int generation,
    _PeerSession session,
    StreamChannel<String> channel,
  ) {
    if (!_admitted(generation, session) ||
        !identical(session.multiplexer!.channel(_commandsProtocol), channel)) {
      return;
    }
    final replicator = session.commandReplicator = CommandReplicator(
      channel: channel.transform(
        StreamChannelTransformer.fromCodec(
          const CommandReplicationMessageCodec(),
        ),
      ),
      eventStore: eventStore,
      logger: logger,
    );
    session.commandRunning = true;
    logger.debug('Peer session ${session.number} starting command replication');
    void ended({String? failure}) {
      if (!_admitted(generation, session) ||
          !identical(session.commandReplicator, replicator)) {
        return;
      }
      if (failure != null) {
        logger.debug(
          'Peer session ${session.number} command replication stopped after failure',
        );
      }
      session.commandRunning = false;
      _publish(failure: failure);
    }

    unawaited(
      replicator.run().then<void>(
        (_) => ended(),
        onError: (Object error, StackTrace stack) {
          ended(failure: 'Sync command replication failed');
        },
      ),
    );
    _publish();
  }

  void _blobSession(
    int generation,
    _PeerSession session,
    StreamChannel<String> channel,
  ) {
    bool current() =>
        _admitted(generation, session) &&
        identical(session.multiplexer!.channel('blobs'), channel);
    if (!current()) return;
    final previous = session.blobReplicator;
    if (previous != null) _cleanup(previous.close);
    session.blobRunning = false;
    session.blobRestartTimer?.cancel();
    void start() {
      if (!current()) return;
      session.blobRestartTimer = null;
      final worker = session.blobReplicator = BlobReplicator(
        channel: channel.transform(
          StreamChannelTransformer.fromCodec(
            const BlobReplicationMessageCodec(),
          ),
        ),
        eventStore: eventStore,
        blobStore: blobStore,
        timerFactory: timerFactory,
        logger: logger,
      );
      session.blobRunning = blobStore != null;
      void ended([String? failure]) {
        if (!_admitted(generation, session) ||
            !identical(session.blobReplicator, worker)) {
          return;
        }
        session.blobRunning = false;
        if (failure != null) {
          logger.debug(
            'Peer session ${session.number} blob replication stopped after failure',
          );
        }
        _publish(failure: failure);
      }

      unawaited(
        worker.run().then<void>(
          (_) => ended(),
          onError: (Object error, StackTrace stack) =>
              ended('Sync blob replication failed'),
        ),
      );
      _publish();
    }

    if (previous == null) {
      start();
    } else {
      session.blobRestartTimer = timerFactory(reconnectInterval, start);
      _publish();
    }
  }

  void _retireSession(_PeerSession session) {
    if (session.closed) return;
    session.closed = true;
    logger.debug('Peer session ${session.number} retired');
    if (identical(_sessions[session.peer.actor], session)) {
      _sessions.remove(session.peer.actor);
    }
    final commandReplicator = session.commandReplicator;
    final messages = session.messages;
    final multiplexer = session.multiplexer;
    session.commandRestartTimer?.cancel();
    session.blobRestartTimer?.cancel();
    if (session.blobSessions != null) _cleanup(session.blobSessions!.cancel);
    if (session.blobReplicator != null) _cleanup(session.blobReplicator!.close);
    final commandSessions = session.commandSessions;
    if (commandSessions != null) _cleanup(commandSessions.cancel);
    if (multiplexer != null) _cleanup(multiplexer.close);
    if (commandReplicator != null) _cleanup(commandReplicator.close);
    _cleanup(session.peer.channel.sink.close);
    if (messages != null) _cleanup(messages.cancel);
    if (multiplexer == null) {
      _cleanup(session.incoming.stream.listen(null).cancel);
    }
    _cleanup(session.incoming.close);
    _publish();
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

class _PeerSession {
  final PeerTransport peer;
  final int number;
  final incoming = StreamController<String>();
  StreamSubscription<String>? messages;
  StreamSubscription<StreamChannel<String>>? commandSessions;
  StreamSubscription<StreamChannel<String>>? blobSessions;
  BlobReplicator? blobReplicator;
  Timer? blobRestartTimer;
  bool blobRunning = false;

  /// A restart delay on failure. This is to prevent spammy restarts.
  Timer? commandRestartTimer;
  bool commandRunning = false;
  CommandReplicator? commandReplicator;
  PeerMultiplexer? multiplexer;
  bool closed = false;

  _PeerSession(this.peer, this.number);
}
