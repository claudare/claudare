import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/id_generator.dart';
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
  final String _transportId;
  final Logger _logger;
  final ProxyConnectionOpener? _openConnection;
  final HttpClient Function() _createHttpClient;
  HttpClient? _connectingClient;
  final TransportTimerFactory _timerFactory;
  final Duration _discoveryInterval;
  final _peers = StreamController<CandidateConnection>();
  final _candidates = <String, ({int id, VirtualChannelController link})>{};
  int _nextConnectionId = 0;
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
    required IdGenerator idGenerator,
    this._openConnection,
    this._createHttpClient = HttpClient.new,
    this._timerFactory = Timer.new,
    Duration discoveryInterval = defaultDiscoveryInterval,
  }) : _discoveryInterval = discoveryInterval,
       _transportId = idGenerator.generateId() {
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
        ProxyInit(transportId: _transportId, group: _config.group).toHeaders(),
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
  Future<void> enableDiscovery() async {
    if (_closed || _socket == null) throw StateError('Transport is not ready');
    if (_discovery == null) _sendDiscovery();
  }

  @override
  Future<void> disableDiscovery() async {
    _discovery?.cancel();
    _discovery = null;
  }

  void _sendDiscovery() {
    if (_closed) return;
    _discovery = _timerFactory(_discoveryInterval, _sendDiscovery);
    _send(ProxyMessageDiscovery(transportId: _transportId));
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
      final remote = message.transportId;
      if (remote == _transportId) return;
      final current = _candidates[remote];
      final initiator = _transportId.compareTo(remote) < 0;
      switch (message) {
        case ProxyMessageDiscovery():
          if (_discovery == null || current != null) return;
          if (initiator) {
            _connectPeer(remote);
          } else {
            _send(ProxyMessageConnectRequest(transportId: remote));
          }
        case ProxyMessageConnectRequest():
          if (initiator && current == null && _discovery != null) {
            _connectPeer(remote);
          }
        case ProxyMessageConnect(:final connectionId):
          if (initiator || (current != null && connectionId <= current.id)) {
            return;
          }
          if (_discovery == null) {
            _disconnect(remote, connectionId);
            return;
          }
          current?.link.close();
          _open(remote, connectionId);
        case ProxyMessageData(:final connectionId, :final data):
          if (current != null && current.id == connectionId) {
            current.link.receive(base64Decode(data));
          }
        case ProxyMessageDisconnect(:final connectionId):
          if (current != null && current.id == connectionId) {
            _candidates.remove(remote);
            current.link.close();
          }
      }
    } on FormatException {
      _logger.warning('Ignored malformed proxy transport message');
    }
  }

  void _connectPeer(String remote) {
    final id = ++_nextConnectionId;
    // The ordered socket delivers this before the first channel record.
    _send(ProxyMessageConnect(transportId: remote, connectionId: id));
    if (!_closed) _open(remote, id);
  }

  void _open(String remote, int id) {
    final link = VirtualChannelController(
      (data) => _send(
        ProxyMessageData(
          transportId: remote,
          connectionId: id,
          data: base64Encode(data),
        ),
      ),
      () {
        if (_candidates[remote]?.id != id) return;
        _candidates.remove(remote);
        _disconnect(remote, id);
      },
    );
    _candidates[remote] = (id: id, link: link);
    _peers.add(CandidateConnection(link.channel));
  }

  void _disconnect(String remote, int id) {
    _send(ProxyMessageDisconnect(transportId: remote, connectionId: id));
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
      for (final candidate in _candidates.values) {
        candidate.link.close();
      }
      _candidates.clear();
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
