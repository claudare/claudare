import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'connectivity.dart';
import 'peer_connection.dart';
import 'replication/blob_replication/blob_replicator.dart';
import 'replication/command_replication/command_replicator.dart';
import 'replication/peering_replication/peering_replication_session.dart';
import 'replication_session.dart';
import 'session_message.dart';
import 'sync_defaults.dart';

/// Runs replication sessions on peers supplied by [connectivity].
///
/// The smaller public key initiates each supported protocol and retries failed
/// sessions after [reconnectInterval]. The caller owns [connectivity] and stores.
class SyncCoordinator {
  final Connectivity connectivity;
  final EventStore eventStore;

  /// Enables blob replication when provided.
  final BlobStore? blobStore;
  final Logger logger;
  final Duration reconnectInterval;
  final Timer Function(Duration delay, void Function() callback) timerFactory;

  final _peers = <PublicKey, _Peer>{};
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
  late final _peering = PeeringReplicationFactory(connectivity.peering);

  StreamSubscription<PeerConnection>? _newPeers;
  bool _closed = false;

  SyncCoordinator({
    required this.connectivity,
    required this.eventStore,
    this.blobStore,
    required this.logger,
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

  /// Subscribes to admitted peers. Call before [Connectivity.start].
  /// Throws [StateError] if already started or closed.
  void start() {
    if (_newPeers != null || _closed) {
      throw StateError('SyncCoordinator cannot be started again');
    }
    _newPeers = connectivity.peerConnectionStream.listen(_discover);
  }

  void _discover(PeerConnection connection) {
    if (_closed || !connectivity.isCurrent(connection)) return;
    _peers[connection.key]?.close();
    final peer = _Peer(this, connection);
    _peers[connection.key] = peer;
    peer.register(_commands, 'command');
    if (_blobs case final blobs?) peer.register(blobs, 'blob');
    peer.register(_peering, 'peering');
    peer.start();
  }

  /// Stops replication, releases its peer channels and leaves [connectivity]
  /// running. Repeated calls are safe.
  Future<void> close() {
    if (_closed) return Future<void>.value();
    _closed = true;
    if (_newPeers case final peers?) _cleanup(peers.cancel);
    for (final peer in _peers.values.toList()) {
      peer.close(notify: true);
    }
    return Future<void>.value();
  }

  void _cleanup(Future<void> Function() operation) {
    unawaited(
      Future<void>.sync(operation).catchError((Object error) {
        logger.error('Sync cleanup failed');
      }),
    );
  }
}

/// Owns the sole subscription and protocol table for this connection.
class _Peer {
  final SyncCoordinator owner;
  final PeerConnection connection;
  final bool initiator;
  final _sessions = <String, _ProtocolSession<Object?>>{};
  late final StreamSubscription<Uint8List> _messages;
  bool _closed = false;

  _Peer(this.owner, this.connection)
    : initiator = owner.connectivity.peering.ownPublicKey < connection.key;

  bool get current => !_closed && owner.connectivity.isCurrent(connection);

  void register<M>(ReplicationSessionFactory<M> factory, String label) {
    _sessions[factory.name] = _ProtocolSession<M>(this, factory, label);
  }

  void start() {
    _messages = connection.channel.stream.listen(
      _receive,
      onError: (Object _) => close(),
      onDone: close,
    );
    unawaited(
      connection.channel.sink.done.then<void>(
        (_) => close(),
        onError: (Object _) => close(),
      ),
    );
    if (initiator) {
      for (final session in _sessions.values) {
        session.propose();
      }
    }
  }

  void send(SessionMessage message) =>
      connection.channel.sink.add(SessionMessage.codec.toBinary(message));

  void _receive(Uint8List bytes) {
    if (!current) return;
    final SessionMessage message;
    try {
      message = SessionMessage.codec.fromBinary(bytes);
    } on FormatException {
      owner.logger.warning('Ignored malformed session frame');
      return;
    }
    final session = _sessions[message.protocol];
    if (session != null) {
      session.receive(message);
    } else if (!initiator && message is SessionMessageStart) {
      send(
        SessionMessageClose(
          message.protocol,
          message.number,
          reason: SessionCloseReason.unsupported,
        ),
      );
    }
  }

  void close({bool notify = false}) {
    if (_closed) return;
    _closed = true;
    owner._peers.remove(connection.key);
    for (final session in _sessions.values) {
      session.stop(notify: notify);
    }
    owner._cleanup(_messages.cancel);
    owner._cleanup(connection.channel.sink.close);
  }
}

/// Keeps the last number even between sessions to reject delayed frames.
class _ProtocolSession<M> {
  final _Peer peer;
  final ReplicationSessionFactory<M> factory;
  final String label;
  int _number = 0;
  bool _pending = false;
  Timer? _timer;
  VirtualChannelController? _controller;
  ReplicationSessionContext<M>? _context;

  _ProtocolSession(this.peer, this.factory, this.label);

  void propose() {
    _pending = true;
    _number++;
    _schedule(() {
      peer.owner.connectivity.reportFailure('Sync $label session timed out');
      stop(notify: true);
      propose();
    });
    peer.send(SessionMessageStart(factory.name, _number));
  }

  void receive(SessionMessage message) {
    if (message is! SessionMessageStart && message.number != _number) return;
    switch (message) {
      case SessionMessageStart(:final number):
        if (peer.initiator || number <= _number) return;
        stop();
        _number = number;
        peer.send(SessionMessageStartAck(factory.name, number));
        _establish();
      case SessionMessageStartAck():
        if (_pending) _establish();
      case SessionMessageData(:final data):
        _controller?.receive(data);
      case SessionMessageClose(:final reason):
        if (!_pending && _controller == null) return;
        stop();
        if (peer.initiator && reason != SessionCloseReason.unsupported) {
          _schedule(propose);
        }
    }
  }

  void _establish() {
    _timer?.cancel();
    _timer = null;
    _pending = false;
    final number = _number;
    final controller = _controller = VirtualChannelController(
      (data) => peer.send(SessionMessageData(factory.name, number, data)),
      () {
        if (!peer.current || number != _number) return;
        stop(notify: true);
        if (peer.initiator) _schedule(propose);
      },
    );
    final context = _context = ReplicationSessionContext<M>(
      peer: peer.connection.key,
      channel: controller.channel,
      factory: factory,
    );
    unawaited(
      context.done.catchError((Object error, StackTrace stack) {
        if (!peer.current || number != _number) return;
        peer.owner.logger.error(
          'Sync $label replication failed (${error.runtimeType})',
          null,
          stack,
        );
        peer.owner.connectivity.reportFailure('Sync $label replication failed');
      }),
    );
    context.start();
  }

  void _schedule(void Function() callback) {
    final owner = peer.owner;
    late final Timer timer;
    timer = owner.timerFactory(owner.reconnectInterval, () {
      if (!peer.current || !identical(timer, _timer)) return;
      _timer = null;
      callback();
    });
    _timer = timer;
  }

  void stop({bool notify = false}) {
    _timer?.cancel();
    _timer = null;
    if (notify && (_pending || _controller != null)) {
      peer.send(SessionMessageClose(factory.name, _number));
    }
    _pending = false;
    _controller?.close();
    _controller = null;
    _context?.close();
    _context = null;
  }
}
