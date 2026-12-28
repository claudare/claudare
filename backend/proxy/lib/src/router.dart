import 'dart:async';
import 'dart:convert';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'pubsub.dart';
import 'memory_direct_pubsub.dart';
import 'memory_broadcast_pubsub.dart';

final _sockets = <String, Map<String, int>>{};
int _nextSocketId = 0;
final directPubsub = MemoryDirectPubSub();
final broadcastPubsub = MemoryBroadcastPubSub();

Router createRouter({required Logger logger}) => Router()
  ..get('/health', _healthHandler)
  ..get('/', (Request request) => _actorHandler(request, logger));

Response _healthHandler(Request req) {
  return Response.ok('Ok');
}

FutureOr<Response> _actorHandler(Request request, Logger logger) {
  final ProxyInit init;
  try {
    init = ProxyInit.fromHeaders(request.headers);
  } on FormatException {
    return Response.badRequest(body: 'Invalid init');
  }

  final wsHandler = webSocketHandler((channel, protocol) {
    final socketId = ++_nextSocketId;
    final group = init.group;
    final scope = '[socket $socketId]';
    logger.info('$scope Connected');
    String? registered;
    Unsubscribe? unsubDirect;
    final Unsubscribe unsubBroadcast = broadcastPubsub.subscribe(group, (
      message,
    ) {
      channel.sink.add(message);
    });

    void unsubscribe() {
      final id = registered;
      if (id != null) {
        final members = _sockets[group]!;
        members.remove(id);
        if (members.isEmpty) _sockets.remove(group);
        unsubDirect?.call();
        registered = null;
      }
      unsubBroadcast();
    }

    channel.stream.listen(
      (message) {
        try {
          if (message is! String) throw const FormatException('Expected text');
          final decoded = ProxyMessage.fromJson(jsonDecode(message));
          if (decoded is ProxyMessageDiscovery) {
            if (registered == null) {
              final members = _sockets.putIfAbsent(group, () => {});
              if (members.containsKey(decoded.discoveryId)) {
                channel.sink.close(4008, 'Already subscribed');
                return;
              }
              // Queue existing identities before peers can reply to the newcomer.
              for (final entry in members.entries) {
                final announcement = ProxyMessageDiscovery(
                  discoveryId: entry.key,
                  socketId: entry.value,
                );
                channel.sink.add(jsonEncode(announcement.toJson()));
              }
              unsubDirect = directPubsub.subscribe(
                _encodePubsubTarget(group, socketId),
                channel.sink.add,
              );
              members[decoded.discoveryId] = socketId;
              registered = decoded.discoveryId;
            } else if (registered != decoded.discoveryId) {
              throw const FormatException('Discovery ID changed');
            }
            broadcastPubsub.publish(
              group,
              jsonEncode(decoded.toJson(senderSocket: socketId)),
            );
          } else if (decoded is ProxyDirectMessage) {
            if (registered == null) {
              throw const FormatException('Missing discovery');
            }
            directPubsub.publish(
              _encodePubsubTarget(group, decoded.socketId),
              jsonEncode(decoded.toJson(senderSocket: socketId)),
            );
          }
        } on FormatException {
          logger.warning('$scope Bad message');
          channel.sink.close(4007, 'Bad message');
        }
      },
      onDone: () {
        unsubscribe();
        logger.info('$scope Disconnected');
      },
      onError: (error) {
        unsubscribe();
        logger.error('$scope Stream error (${error.runtimeType})');
        channel.sink.close(4011, 'Stream error');
      },
      cancelOnError: true,
    );
  });

  return wsHandler(request);
}

String _encodePubsubTarget(String group, int socketId) => '$group/$socketId';
