import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:transport_proxy/transport_proxy.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Peer {
  final int id;
  final WebSocketChannel channel;
  late final ProxyHeartbeat heartbeat;
  Uuid4? discoveryId;
  bool advertised = false;

  _Peer(this.id, this.channel);

  void send(ProxyServerMessage message) {
    sendBytes(ProxyServerMessage.codec.toBinary(message));
  }

  void sendBytes(Uint8List bytes) {
    channel.sink.add(bytes);
    heartbeat.sent();
  }
}

class _Room {
  final Logger logger;
  final TransportTimerFactory timerFactory;
  final void Function() onEmpty;
  final _peers = <int, _Peer>{};
  int _next = 0;
  _Room(this.logger, this.timerFactory, this.onEmpty);

  void register(WebSocketChannel channel) {
    if (_peers.length >= 8) {
      _close(channel, ProxyCloseReason.roomFull);
      return;
    }
    final peer = _Peer(++_next, channel);
    _peers[peer.id] = peer;
    peer.heartbeat = ProxyHeartbeat(
      timerFactory,
      () => peer.send(const ProxyServerMessageKeepalive()),
      () => _remove(peer, ProxyCloseReason.timeout),
    );
    for (final other in _peers.values) {
      if (other.discoveryId case final id?) {
        peer.send(
          ProxyServerMessageDiscovery(socketId: other.id, discoveryId: id),
        );
      }
    }
    channel.stream.listen(
      (frame) {
        if (!_peers.containsKey(peer.id)) return;
        try {
          if (frame is! Uint8List) {
            throw const FormatException('Expected binary frame');
          }
          final message = ProxyClientMessage.codec.fromBinary(frame);
          peer.heartbeat.received();
          _receive(peer, message);
        } on FormatException {
          logger.warning('Invalid proxy frame');
          _remove(peer, ProxyCloseReason.badMessage);
        }
      },
      onDone: () => _remove(peer, ProxyCloseReason.normal),
      onError: (Object _) => _remove(peer, ProxyCloseReason.streamError),
      cancelOnError: true,
    );
    unawaited(
      channel.sink.done.then<void>(
        (_) => _remove(peer, ProxyCloseReason.normal),
        onError: (Object _) => _remove(peer, ProxyCloseReason.streamError),
      ),
    );
  }

  void _receive(_Peer peer, ProxyClientMessage message) {
    switch (message) {
      case ProxyClientMessageKeepalive():
        return;
      case ProxyClientMessageDiscovery(:final discoveryId):
        if (peer.discoveryId == discoveryId) return;
        peer.advertised = true;
        peer.discoveryId = discoveryId;
        _broadcast(
          peer,
          ProxyServerMessageDiscovery(
            socketId: peer.id,
            discoveryId: discoveryId,
          ),
        );
      case ProxyClientMessageWithdraw():
        if (peer.discoveryId == null) return;
        peer.discoveryId = null;
        _broadcast(peer, ProxyServerMessageWithdraw(socketId: peer.id));
      case ProxyClientMessageDirect(:final socketId, :final data):
        final target = _peers[socketId];
        if (!peer.advertised ||
            target == null ||
            !target.advertised ||
            target == peer) {
          return;
        }
        target.send(ProxyServerMessageDirect(socketId: peer.id, data: data));
    }
  }

  void _broadcast(_Peer sender, ProxyServerMessage message) {
    final bytes = ProxyServerMessage.codec.toBinary(message);
    for (final peer in _peers.values) {
      if (peer != sender) peer.sendBytes(bytes);
    }
  }

  void _remove(_Peer peer, ProxyCloseReason reason) {
    if (_peers.remove(peer.id) == null) return;
    peer.heartbeat.close();
    _close(peer.channel, reason);
    if (_peers.isEmpty) {
      onEmpty();
    } else if (peer.advertised) {
      _broadcast(peer, ProxyServerMessageLeft(socketId: peer.id));
    }
  }
}

void _close(WebSocketChannel channel, ProxyCloseReason reason) {
  channel.sink.close(reason.value, reason.name).ignore();
}

/// Creates an isolated proxy server with group-scoped rooms.
Router createRouter({
  required Logger logger,
  TransportTimerFactory timerFactory = Timer.new,
}) {
  final rooms = <String, _Room>{};
  return Router()
    ..get('/health', (Request request) => Response.ok('Ok'))
    ..get('/', (Request request) {
      final ProxyInit init;
      try {
        init = ProxyInit.fromHeaders(request.headers);
      } on FormatException {
        return Response.badRequest(body: 'Invalid init');
      }
      final group = init.group;
      return webSocketHandler((channel, protocol) {
        if (protocol != ProxyInit.subprotocol) {
          _close(channel, ProxyCloseReason.protocolMismatch);
          return;
        }
        final room = rooms.putIfAbsent(
          group,
          () => _Room(logger, timerFactory, () => rooms.remove(group)),
        );
        room.register(channel);
      }, protocols: const [ProxyInit.subprotocol])(request);
    });
}
