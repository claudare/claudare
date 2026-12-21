import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:peering/peering.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'replication/blob_replication/blob_replication_message.dart';
import 'replication/blob_replication/blob_replicator.dart';
import 'replication/command_replication/command_replication_message.dart';
import 'replication/command_replication/command_replicator.dart';
import 'replication/peering_replication/peering_replication_message.dart';
import 'replication/peering_replication/peering_replication_session.dart';
import 'replication_session.dart';
import 'sync_defaults.dart';
import 'sync_snapshot.dart';

/// Creates a transport for the current settings, or returns null to stay idle.
typedef TransportFactory = Transport? Function();

/// Owns background transport and replication lifetimes.
///
/// Checks trust at admission and after committed peering changes.
/// Protocol failures restart replication on the same peer connection after
/// [reconnectInterval]. Injected stores remain open.
class SyncCoordinator {
  final EventStore eventStore;

  /// Enables blob replication when provided.
  final BlobStore? blobStore;
  final Peering peering;
  final TransportFactory createTransport;
  final Logger logger;
  final TimeProvider timeProvider;
  final Duration reconnectInterval;
  final Timer Function(Duration delay, void Function() callback) timerFactory;

  final Map<String, _PeerSession> _sessions = {};
  late final _commands = CommandReplicationFactory(
    eventStore: eventStore,
    logger: logger,
  );
  late final _blobs = switch (blobStore) {
    final store? => BlobReplicationFactory(
      eventStore: eventStore,
      blobStore: store,
      timerFactory: timerFactory,
    ),
    null => null,
  };
  late final _peering = PeeringReplicationFactory(peering);
  final _changes = StreamController<SyncSnapshot>.broadcast();
  SyncSnapshot _snapshot = SyncSnapshot(connection: SyncConnectionState.idle);
  Transport? _transport;
  StreamSubscription<PeerTransport>? _discovery;
  StreamSubscription<PublicKey>? _peeringChanges;
  ProxyTransportConfig? _transportConfig;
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
                (session.commands.running || session.blobs.running),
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
    _peeringChanges = peering.changes.listen((_) {
      // Let snapshot listeners forward the removal before retiring the peer.
      scheduleMicrotask(_peeringChanged);
    });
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
      if (_peeringChanges != null) _cleanup(_peeringChanges!.cancel);
      _retireTransport();
      _publish(connection: SyncConnectionState.closed);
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
        _publish(connection: SyncConnectionState.idle);
        return;
      }
      _publish(
        connection: _snapshot.connection == SyncConnectionState.reconnecting
            ? SyncConnectionState.reconnecting
            : SyncConnectionState.connecting,
      );
      _scheduleRetry(attemptGeneration: generation);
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
          connection: SyncConnectionState.reconnecting,
          failure: 'Sync connection attempt timed out',
        );
      }
      unawaited(_connect());
    });
    _reconnect = timer;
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
    _admit(generation, session);
  }

  void _admit(int generation, _PeerSession session) {
    try {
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
      final peer = PublicKey.fromString(session.peer.actor);
      session.key = peer;
      if (!_admitted(generation, session)) return;
      final rejection = _rejection(peer);
      if (rejection != null) {
        logger.debug('Peer session ${session.number} rejected: $rejection');
        _retireSession(session);
        return;
      }
      logger.debug('Peer session ${session.number} admitted');
      session.multiplexer = PeerMultiplexer(
        StreamChannel<Uint8List>(
          session.incoming.stream,
          session.peer.channel.sink,
        ),
      );
      _replicate(generation, session, session.commands, _commands);
      if (_blobs != null) {
        _replicate(generation, session, session.blobs, _blobs);
      }
      _replicate(generation, session, session.peering, _peering);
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

  String? _rejection(PublicKey peer) => peering.isRemoved
      ? 'local device removed'
      : peer == peering.ownPublicKey
      ? 'local device'
      : switch (peering.getPeerStatus(peer)) {
          PeerStatus.unknown => 'unknown device',
          PeerStatus.removed => 'removed device',
          PeerStatus.active => null,
        };

  void _peeringChanged() {
    if (_closed) return;
    for (final session in _sessions.values.toList()) {
      if (_rejection(session.key) != null) _retireSession(session);
    }
    final removed = peering.isRemoved;
    if (!removed && _transportConfig == peering.proxyConfig) return;

    _generation++;
    _reconnect?.cancel();
    _reconnect = null;
    _retireTransport();
    if (removed) {
      _publish(connection: SyncConnectionState.idle);
    } else {
      unawaited(_connect());
    }
  }

  void _replicate<Message>(
    int generation,
    _PeerSession session,
    _Replication<Message> replication,
    ReplicationSessionFactory<Message> factory,
  ) {
    final multiplexer = session.multiplexer!;
    final label = replication.label;
    replication.sessions = multiplexer.sessions(factory.name).listen((channel) {
      bool current() =>
          _admitted(generation, session) &&
          identical(multiplexer.channel(factory.name), channel);
      if (!current()) return;
      void start() {
        if (!current()) return;
        replication.restart = null;
        final ctx = replication.context = ReplicationSessionContext(
          peer: session.key,
          channel: channel,
          factory: factory,
        );
        void ended([Object? error, StackTrace? stack]) {
          if (!_admitted(generation, session) ||
              !identical(replication.context, ctx)) {
            return;
          }
          if (error != null) {
            logger.error(
              'Peer session ${session.number} $label replication failed (${error.runtimeType})',
              null,
              stack,
            );
            _publish(failure: 'Sync $label replication failed');
          } else if (replication != session.peering) {
            _publish();
          }
        }

        unawaited(ctx.done.then<void>((_) => ended(), onError: ended));
        ctx.start();
        if (replication != session.peering) _publish();
      }

      final previous = replication.context;
      if (previous == null) {
        start();
      } else {
        previous.close();
        replication.restart?.cancel();
        replication.restart = timerFactory(reconnectInterval, start);
        if (replication != session.peering) _publish();
      }
    });
  }

  void _retireSession(_PeerSession session) {
    if (session.closed) return;
    session.closed = true;
    logger.debug('Peer session ${session.number} retired');
    if (identical(_sessions[session.peer.actor], session)) {
      _sessions.remove(session.peer.actor);
    }
    final messages = session.messages;
    final multiplexer = session.multiplexer;
    for (final replication in [
      session.commands,
      session.blobs,
      session.peering,
    ]) {
      replication.restart?.cancel();
      if (replication.sessions case final sessions?) _cleanup(sessions.cancel);
      replication.context?.close();
    }
    if (multiplexer != null) _cleanup(multiplexer.close);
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
  late final PublicKey key;
  final incoming = StreamController<Uint8List>();
  StreamSubscription<Uint8List>? messages;
  final commands = _Replication<CommandReplicationMessage>('command');
  final blobs = _Replication<BlobReplicationMessage>('blob');
  final peering = _Replication<PeeringReplicationMessage>('peering');
  PeerMultiplexer? multiplexer;
  bool closed = false;

  _PeerSession(this.peer, this.number);
}

class _Replication<Message> {
  final String label;
  StreamSubscription<StreamChannel<Uint8List>>? sessions;
  ReplicationSessionContext<Message>? context;
  Timer? restart;

  new(this.label);

  bool get running => context?.closed == false;
}
