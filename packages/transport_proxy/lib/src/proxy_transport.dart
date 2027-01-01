import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:transport/transport.dart';
import 'package:web_socket_channel/io.dart';

import 'direct_message.dart';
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
      case ProxyServerMessageDirect(:final socketId, :final data):
        _receiveDirect(socketId, data);
    }
  }

  void _sendDirect(int socketId, DirectMessage message) {
    _send(
      ProxyClientMessageDirect(
        socketId: socketId,
        data: DirectMessage.codec.toBinary(message),
      ),
    );
  }

  void _receiveDirect(int socketId, Uint8List data) {
    final DirectMessage message;
    try {
      message = DirectMessage.codec.fromBinary(data);
    } on FormatException {
      _logger.warning('Invalid direct message');
      return;
    }
    switch (message) {
      case DirectMessageData(:final data):
        _remotes[socketId]?.channel?.receive(data);
      case DirectMessageDial(:final dialId):
        _incoming(socketId, dialId);
      case DirectMessageAccept(:final dialId):
        final remote = _remotes[socketId];
        if (remote != null &&
            remote.dialId == dialId &&
            remote.channel == null) {
          _establish(remote, dialId);
        }
      case DirectMessageClose(:final dialId):
        final remote = _remotes[socketId];
        if (remote?.dialId == dialId) remote!.release();
    }
  }

  bool _eligible(_Remote remote) =>
      _own != null && _allowed.contains(remote.id);

  void _dial(_Remote remote) {
    if (_closed || remote.dialId != null) return;
    final dialId = remote.dialId = ++remote.lastDialId;
    remote.dialedId = remote.id!;
    _sendDirect(remote.socketId, DirectMessageDial(dialId: dialId));
  }

  void _incoming(int socketId, int dialId) {
    final own = _own;
    final remote = _remotes.putIfAbsent(socketId, () => _Remote(socketId));
    // Crossed requests share a connection. Both wait for acceptance, but only
    // the lower discovery ID initiates the peer handshake.
    final crossed =
        own != null && remote.dialId == dialId && remote.channel == null;
    if (crossed) {
      final dialed = remote.dialedId;
      if (dialed == own) {
        _closeConnection(remote, dialId);
        return;
      }
      if (dialed != null && own > dialed) remote.dialedId = null;
    } else {
      if (dialId <= remote.lastDialId) return;
      remote.lastDialId = dialId;
      if (own == null || remote.channel != null) {
        _sendDirect(remote.socketId, DirectMessageClose(dialId: dialId));
        return;
      }
      remote.dialId = dialId;
      remote.dialedId = null;
    }
    _sendDirect(remote.socketId, DirectMessageAccept(dialId: dialId));
    if (!crossed) _establish(remote, dialId);
  }

  void _establish(_Remote remote, int dialId) {
    if (_closed) return;
    final channel = remote.channel = VirtualChannelController((data) {
      if (remote.dialId == dialId) {
        _sendDirect(remote.socketId, DirectMessageData(data: data));
      }
    }, () => _closeConnection(remote, dialId));
    _peers.add(
      CandidateConnection(channel.channel, peerDiscoveryId: remote.dialedId),
    );
  }

  void _cancelDial(_Remote remote) {
    final dialId = remote.dialId;
    if (dialId != null && remote.channel == null) {
      _closeConnection(remote, dialId);
    }
  }

  void _closeConnection(_Remote remote, int dialId) {
    if (remote.dialId != dialId) return;
    remote.release();
    _sendDirect(remote.socketId, DirectMessageClose(dialId: dialId));
  }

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
  // Declining a newer dial advances the counter but keeps the live ID.
  int lastDialId = 0;
  int? dialId;
  Uuid4? dialedId;
  VirtualChannelController? channel;

  _Remote(this.socketId);

  void release() {
    dialId = null;
    dialedId = null;
    channel?.close();
    channel = null;
  }
}
