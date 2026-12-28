import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:transport/transport.dart';
import 'package:web_socket_channel/io.dart';

import 'proxy_config.dart';
import 'proxy_init.dart';
import 'proxy_message.dart';

/// Opens a ready connection using the supplied proxy initialization headers.
typedef ProxyConnectionOpener = Future<StreamChannel<Object?>> Function(
  String url,
  Map<String, String> headers,
);

/// Creates a cancellable, one-shot timer.
typedef TransportTimerFactory = Timer Function(Duration delay, void Function());

/// Discovers virtual channels over a single shared WebSocket.
class ProxyTransport implements Transport {
  static const defaultDiscoveryInterval = Duration(seconds: 15);

  final ProxyTransportConfig _config;
  Uuid4? _own;
  Set<Uuid4> _allowed = {};
  final _sockets = <Uuid4, int>{};
  final _remotes = <int, _Remote>{};
  final Logger _logger;
  final ProxyConnectionOpener? _openConnection;
  final HttpClient Function() _createHttpClient;
  HttpClient? _connectingClient;
  final TransportTimerFactory _timerFactory;
  final Duration _discoveryInterval;
  final _peers = StreamController<CandidateConnection>();
  final _done = Completer<void>();
  StreamChannel<Object?>? _socket;
  StreamSubscription<Object?>? _messages;
  Timer? _discovery;
  bool _started = false;
  bool _closed = false;
  Future<void>? _closing;

  ProxyTransport({
    required this._config,
    required this._logger,
    this._openConnection,
    this._createHttpClient = HttpClient.new,
    this._timerFactory = Timer.new,
    Duration discoveryInterval = defaultDiscoveryInterval,
  }) : _discoveryInterval = discoveryInterval {
    if (discoveryInterval <= Duration.zero) {
      throw ArgumentError('Discovery interval must be positive');
    }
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
    if (_own != null && _own != ownDiscoveryId) {
      throw StateError('Discovery ID changed');
    }
    _own = ownDiscoveryId;
    final next = peerDiscoveryIds.toSet();
    final added = next.difference(_allowed).isNotEmpty;
    _allowed = next;
    if (_discovery == null || added) {
      _discovery?.cancel();
      _sendDiscovery();
    }
  }

  @override
  Future<void> disableDiscovery() async {
    _discovery?.cancel();
    _discovery = null;
  }

  void _sendDiscovery() {
    if (_closed) return;
    _discovery = _timerFactory(_discoveryInterval, _sendDiscovery);
    _send(ProxyMessageDiscovery(discoveryId: _own!.toString()));
  }

  void _send(ProxyMessage message) {
    if (_closed) return;
    try {
      _socket!.sink.add(jsonEncode(message.toJson()));
    } on Exception catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _receive(Object? frame) {
    if (_closed) return;
    try {
      if (frame is! String) throw const FormatException('Expected text');
      final message = ProxyMessage.fromJson(jsonDecode(frame));
      final socket = message.socketId;
      final own = _own;
      if (own == null || socket == null) return;
      if (message is ProxyMessageDiscovery) {
        final id = Uuid4.fromString(message.discoveryId);
        if (id == own) return;
        final previous = _sockets[id];
        if (previous != null && previous > socket) return;
        if (previous != socket) {
          if (previous != null) _remotes.remove(previous)?.link?.close();
          _sockets[id] = socket;
          _remotes[socket] = _Remote(id, socket);
        }
      }

      final remote = _remotes[socket];
      if (remote == null) return;
      final enabled =
          _discovery != null && _allowed.contains(remote.discoveryId);
      final initiator = own < remote.discoveryId;
      switch (message) {
        case ProxyMessageDiscovery():
          if (!enabled || remote.link != null) return;
          if (initiator) {
            _connectPeer(remote);
          } else {
            _send(ProxyMessageConnectRequest(socketId: socket));
          }
        case ProxyMessageConnectRequest():
          if (initiator && remote.link == null && enabled) _connectPeer(remote);
        case ProxyMessageConnect(:final connectionId):
          if (initiator || connectionId <= remote.connectionId) return;
          if (!enabled) {
            _disconnect(socket, connectionId);
            return;
          }
          remote.connectionId = connectionId;
          remote.link?.close();
          _open(remote);
        case ProxyMessageData(:final connectionId, :final data):
          if (remote.connectionId == connectionId) {
            remote.link?.receive(base64Decode(data));
          }
        case ProxyMessageDisconnect(:final connectionId):
          if (remote.connectionId == connectionId) {
            remote.link?.close();
            remote.link = null;
          }
      }
    } on FormatException {
      _logger.warning('Ignored malformed proxy transport message');
    }
  }

  void _connectPeer(_Remote remote) {
    // The ordered socket delivers this before the first channel record.
    _send(
      ProxyMessageConnect(
        socketId: remote.socketId,
        connectionId: ++remote.connectionId,
      ),
    );
    if (!_closed) _open(remote);
  }

  void _open(_Remote remote) {
    final socket = remote.socketId;
    final id = remote.connectionId;
    final link = VirtualChannelController(
      (data) => _send(
        ProxyMessageData(
          socketId: socket,
          connectionId: id,
          data: base64Encode(data),
        ),
      ),
      () {
        if (remote.connectionId != id || _remotes[socket] != remote) return;
        remote.link = null;
        _disconnect(socket, id);
      },
    );
    remote.link = link;
    _peers.add(CandidateConnection(remote.discoveryId, link.channel));
  }

  void _disconnect(int socket, int id) {
    _send(ProxyMessageDisconnect(socketId: socket, connectionId: id));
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
    _connectingClient?.close(force: true);
    _connectingClient = null;
    _closing = Future<void>.microtask(() async {
      _discovery?.cancel();
      for (final remote in _remotes.values) {
        remote.link?.close();
      }
      _remotes.clear();
      _sockets.clear();
      // Stream completion must not wait for a consumer to attach or resume.
      unawaited(_peers.close());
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
  final Uuid4 discoveryId;
  final int socketId;
  int connectionId = 0;
  VirtualChannelController? link;

  _Remote(this.discoveryId, this.socketId);
}
