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
import 'proxy_close_reason.dart';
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
///
/// Each socket pair exchanges one reset in each direction before first use
/// and on restart. Crossed requests produce a single [CandidateConnection].
/// A pending reset waits for the peer's reset or socket departure. Changes
/// to the discovery filter do not start a second exchange.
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
        protocols: const [ProxyInit.subprotocol],
        headers: headers,
        customClient: client,
      );
      if (socket.protocol != ProxyInit.subprotocol) {
        const reason = ProxyCloseReason.protocolMismatch;
        unawaited(socket.close(reason.value, reason.name));
        throw const WebSocketException('Proxy subprotocol mismatch');
      }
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
    Set<Uuid4> peerDiscoveryIds,
  ) async {
    if (_closed || _socket == null) throw StateError('Transport is not ready');
    final changed = _own != ownDiscoveryId;
    final previous = _allowed;
    _own = ownDiscoveryId;
    _allowed = Set.unmodifiable(peerDiscoveryIds);
    if (changed) {
      _send(ProxyClientMessageDiscovery(discoveryId: ownDiscoveryId));
    }
    for (final remote in _remotes.values) {
      if (changed || !previous.contains(remote.discoveryId)) {
        _requestReset(remote);
      }
    }
  }

  @override
  Future<void> disableDiscovery() async {
    if (_own == null) return;
    _own = null;
    _allowed = {};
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
        if (remote.discoveryId == discoveryId) return;
        remote.discoveryId = discoveryId;
        _requestReset(remote);
      case ProxyServerMessageWithdraw(:final socketId):
        _remotes[socketId]?.discoveryId = null;
      case ProxyServerMessageLeft(:final socketId):
        _remotes.remove(socketId)?.closeChannel();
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
      case DirectMessageClose():
        _remotes[socketId]?.closeChannel();
      case DirectMessageReset():
        final remote = _remotes.putIfAbsent(socketId, () => _Remote(socketId));
        _receiveReset(remote, message);
    }
  }

  void _requestReset(_Remote remote) {
    if (_closed || _own == null || !_allowed.contains(remote.discoveryId)) {
      return;
    }
    if (remote.channel != null || remote.resetRequestedAs != null) return;
    remote.resetRequestedAs = _own;
    _sendDirect(remote.socketId, DirectMessageReset.request);
  }

  void _receiveReset(_Remote remote, DirectMessageReset reset) {
    final requestedAs = remote.resetRequestedAs;
    if (requestedAs == null) {
      if (reset != DirectMessageReset.request) return;
      remote.closeChannel();
      // Reply even when disabled. Our Withdraw reaches the peer first.
      _sendDirect(remote.socketId, DirectMessageReset.reply);
      if (_own != null) _establish(remote);
      return;
    }

    remote.resetRequestedAs = null;
    final peer = remote.discoveryId;
    if (peer == null) return;

    // A crossed request is also incoming, so it survives filter removal.
    // Only the lower discovery ID starts identification in that case.
    final crossed = reset == DirectMessageReset.request;
    final eligible = crossed ? requestedAs != peer : _allowed.contains(peer);
    if (_own == null || !eligible) {
      _sendDirect(remote.socketId, const DirectMessageClose());
      return;
    }
    final initiator = !crossed || requestedAs < peer;
    _establish(remote, peerDiscoveryId: initiator ? peer : null);
  }

  void _establish(_Remote remote, {Uuid4? peerDiscoveryId}) {
    if (_closed) return;
    final controller = remote.channel = VirtualChannelController(
      (data) {
        _sendDirect(remote.socketId, DirectMessageData(data: data));
      },
      () {
        remote.channel = null;
        _sendDirect(remote.socketId, const DirectMessageClose());
      },
    );
    _peers.add(
      CandidateConnection(controller.channel, peerDiscoveryId: peerDiscoveryId),
    );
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
        remote.closeChannel();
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
  Uuid4? discoveryId;

  // Keep the advertised ID from the request until the peer's reset arrives.
  // Ordered delivery puts all data and closes from the old channel before it.
  Uuid4? resetRequestedAs;
  VirtualChannelController? channel;

  _Remote(this.socketId);

  void closeChannel() {
    channel?.close();
    channel = null;
  }
}
