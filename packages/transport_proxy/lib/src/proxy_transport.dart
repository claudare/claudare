import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:transport/transport.dart';
import 'package:web_socket_channel/io.dart';

import 'proxy_client_message.dart';
import 'proxy_config.dart';
import 'proxy_heartbeat.dart';
import 'proxy_init.dart';
import 'proxy_server_message.dart';

/// Opens a ready connection using the supplied proxy initialization headers.
typedef ProxyConnectionOpener = Future<StreamChannel<Object?>> Function(
  String url,
  Map<String, String> headers,
);

/// Discovers virtual channels over a single shared WebSocket.
class ProxyTransport implements Transport {
  final ProxyTransportConfig _config;
  Uuid4? _own;
  Set<Uuid4> _allowed = {};
  final _remotes = <int, _Remote>{};
  final Logger _logger;
  final ProxyConnectionOpener? _openConnection;
  final HttpClient Function() _createHttpClient;
  HttpClient? _connectingClient;
  final TransportTimerFactory _timerFactory;

  final _peers = StreamController<CandidateConnection>();
  final _done = Completer<void>();
  StreamChannel<Object?>? _socket;
  StreamSubscription<Object?>? _messages;
  ProxyHeartbeat? _heartbeat;
  bool _started = false;
  bool _closed = false;
  Future<void>? _closing;

  ProxyTransport({
    required this._config,
    required this._logger,
    this._openConnection,
    this._createHttpClient = HttpClient.new,
    this._timerFactory = Timer.new,
  }) {
    _done.future.ignore();
  }

  Future<StreamChannel<Object?>> _connect(
    String url,
    Map<String, String> headers,
  ) async {
    final client = _connectingClient = _createHttpClient();
    try {
      final socket = await WebSocket.connect(
        url,
        headers: headers,
        customClient: client,
      );
      final channel = IOWebSocketChannel(socket);
      await channel.ready;
      return channel;
    } finally {
      if (identical(_connectingClient, client)) _connectingClient = null;
      client.close(force: true);
    }
  }

  @override
  Stream<CandidateConnection> get candidateConnections => _peers.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> start() async {
    if (_started || _closed) {
      throw StateError('Transport cannot be started again');
    }
    _started = true;
    try {
      final socket = await (_openConnection ?? _connect)(
        _config.url,
        ProxyInit(group: _config.group).toHeaders(),
      );
      if (_closed) {
        unawaited(_cleanup(socket.sink.close));
        unawaited(
          _cleanup(
            () => socket.stream
                .listen(null, onError: (Object error, StackTrace stack) {})
                .cancel(),
          ),
        );
        return;
      }
      _socket = socket;
      _heartbeat = ProxyHeartbeat(
        _timerFactory,
        () => _send(const ProxyClientMessageKeepalive()),
        () => _fail(TimeoutException('Proxy timed out'), StackTrace.current),
      );
      _messages = socket.stream.listen(
        _receive,
        onError: _fail,
        onDone: () => unawaited(close()),
      );
      unawaited(socket.sink.done.then<void>((_) => close(), onError: _fail));
      _logger.info('Proxy transport started');
    } on Exception {
      unawaited(_cleanup(close));
      rethrow;
    }
  }

  @override
  Future<void> enableDiscovery(
    Uuid4 ownDiscoveryId,
    List<Uuid4> peerDiscoveryIds,
  ) async {
    if (_closed || _socket == null) throw StateError('Transport is not ready');
    final changed = _own != ownDiscoveryId;
    final previous = _allowed;
    _own = ownDiscoveryId;
    _allowed = peerDiscoveryIds.toSet();
    if (changed) {
      _send(ProxyClientMessageDiscovery(discoveryId: ownDiscoveryId));
    }
    for (final remote in _remotes.values) {
      if (!_eligible(remote)) {
        _cancelDial(remote);
      } else if (changed || !previous.contains(remote.id)) {
        _dial(remote);
      }
    }
  }

  @override
  Future<void> disableDiscovery() async {
    if (_own == null) return;
    _own = null;
    _allowed = {};
    for (final remote in _remotes.values) {
      _cancelDial(remote);
    }
    _send(const ProxyClientMessageWithdraw());
  }

  void _send(ProxyClientMessage message) {
    if (_closed) return;
    try {
      _socket!.sink.add(ProxyClientMessage.codec.toBinary(message));
      _heartbeat!.sent();
    } on Exception catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _receive(Object? frame) {
    if (_closed) return;
    final ProxyServerMessage message;
    try {
      if (frame is! Uint8List) {
        throw const FormatException('Expected binary frame');
      }
      message = ProxyServerMessage.codec.fromBinary(frame);
    } on FormatException catch (error, stack) {
      _fail(error, stack);
      return;
    }
    _heartbeat!.received();
    switch (message) {
      case ProxyServerMessageKeepalive():
        return;
      case ProxyServerMessageDiscovery(:final socketId, :final discoveryId):
        final remote = _remotes.putIfAbsent(socketId, () => _Remote(socketId));
        if (remote.id == discoveryId) return;
        _cancelDial(remote);
        remote.id = discoveryId;
        if (_eligible(remote)) _dial(remote);
      case ProxyServerMessageWithdraw(:final socketId):
        final remote = _remotes[socketId];
        if (remote == null) return;
        remote.id = null;
        _cancelDial(remote);
      case ProxyServerMessageLeft(:final socketId):
        _remotes.remove(socketId)?.release();
      case ProxyServerMessageReceiveData(:final socketId, :final data):
        _remotes[socketId]?.link?.receive(data);
      case ProxyServerMessageLink(:final socketId, :final linkId):
        _incoming(socketId, linkId);
      case ProxyServerMessageLinkAck(:final socketId, :final linkId):
        final remote = _remotes[socketId];
        if (remote != null && remote.linkId == linkId && remote.link == null) {
          _establish(remote, linkId);
        }
      case ProxyServerMessageLinkClose(:final socketId, :final linkId):
        final remote = _remotes[socketId];
        if (remote?.linkId == linkId) remote!.release();
    }
  }

  bool _eligible(_Remote remote) =>
      _own != null && _allowed.contains(remote.id);

  void _dial(_Remote remote) {
    if (_closed || remote.linkId != null) return;
    final linkId = remote.linkId = ++remote.lastId;
    remote.dialedId = remote.id!;
    _send(ProxyClientMessageLink(socketId: remote.socketId, linkId: linkId));
  }

  void _incoming(int socketId, int linkId) {
    final own = _own;
    final remote = _remotes.putIfAbsent(socketId, () => _Remote(socketId));
    // Crossed requests share a link. Both wait for their own ack, but only
    // the lower discovery ID initiates the peer handshake.
    final crossed =
        own != null && remote.linkId == linkId && remote.link == null;
    if (crossed) {
      final dialed = remote.dialedId;
      if (dialed == own) {
        _closeLink(remote, linkId);
        return;
      }
      if (dialed != null && own > dialed) remote.dialedId = null;
    } else {
      if (linkId <= remote.lastId) return;
      remote.lastId = linkId;
      if (own == null || remote.link != null) {
        _sendClose(socketId, linkId);
        return;
      }
      remote.linkId = linkId;
      remote.dialedId = null;
    }
    _send(ProxyClientMessageLinkAck(socketId: socketId, linkId: linkId));
    if (!crossed) _establish(remote, linkId);
  }

  void _establish(_Remote remote, int linkId) {
    if (_closed) return;
    final link = remote.link = VirtualChannelController((data) {
      if (remote.linkId == linkId) {
        _send(
          ProxyClientMessageSendData(socketId: remote.socketId, data: data),
        );
      }
    }, () => _closeLink(remote, linkId));
    _peers.add(
      CandidateConnection(link.channel, peerDiscoveryId: remote.dialedId),
    );
  }

  void _cancelDial(_Remote remote) {
    final linkId = remote.linkId;
    if (linkId != null && remote.link == null) _closeLink(remote, linkId);
  }

  void _closeLink(_Remote remote, int linkId) {
    if (remote.linkId != linkId) return;
    remote.release();
    _sendClose(remote.socketId, linkId);
  }

  void _sendClose(int socketId, int linkId) =>
      _send(ProxyClientMessageLinkClose(socketId: socketId, linkId: linkId));

  void _fail(Object error, StackTrace stack) {
    if (error is Error) Error.throwWithStackTrace(error, stack);
    if (_closed) return;
    _logger.error('Proxy transport failed (${error.runtimeType})', null, stack);
    _done.completeError(error, stack);
    unawaited(close());
  }

  @override
  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    // End discovery before peer loss can trigger a new discovery request.
    // A paused or absent listener must not block shutdown.
    unawaited(_peers.close());
    _connectingClient?.close(force: true);
    _connectingClient = null;
    _closing = Future<void>.microtask(() async {
      _heartbeat?.close();
      for (final remote in _remotes.values) {
        remote.release();
      }
      _remotes.clear();

      await Future.wait([
        _cleanup(() async => _messages?.cancel()),
        _cleanup(() async => _socket?.sink.close()),
      ]);
      _logger.info('Proxy transport closed');
      if (!_done.isCompleted) _done.complete();
    });
    return _closing!;
  }

  Future<void> _cleanup(Future<void> Function() action) async {
    try {
      await action();
    } on Exception {
      _logger.warning('Proxy connection cleanup failed');
    }
  }
}

class _Remote {
  final int socketId;
  Uuid4? id;
  // Declining a newer request advances the counter but keeps the live ID.
  int lastId = 0;
  int? linkId;
  Uuid4? dialedId;
  VirtualChannelController? link;

  _Remote(this.socketId);

  void release() {
    linkId = null;
    dialedId = null;
    link?.close();
    link = null;
  }
}
