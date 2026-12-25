import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:transport_proxy/transport_proxy.dart';

import 'pubsub.dart';
import 'memory_direct_pubsub.dart';
import 'memory_broadcast_pubsub.dart';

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
    final thisTransportId = init.transportId;
    final group = init.group;

    final scope = '[$group/$thisTransportId]';
    logger.info('$scope Connected');

    late final Unsubscribe unsubDirect;
    try {
      unsubDirect = directPubsub.subscribe(
        _encodePubsubTarget(group, thisTransportId),
        (message) {
          channel.sink.add(message);
        },
      );
    } catch (_) {
      logger.warning('$scope Already subscribed');
      channel.sink.close(WebSocketStatus.policyViolation, 'Already subscribed');
      return;
    }
    final Unsubscribe unsubBroadcast = broadcastPubsub.subscribe(group, (
      message,
    ) {
      channel.sink.add(message);
    });

    void unsubscribe() {
      unsubDirect();
      unsubBroadcast();
    }

    channel.stream.listen(
      (message) {
        try {
          if (message is! String) throw const FormatException('Expected text');
          final decoded = ProxyMessage.fromJson(jsonDecode(message));
          final forwarded = jsonEncode(decoded.toJson(sender: thisTransportId));
          if (decoded is ProxyMessageDiscovery) {
            broadcastPubsub.publish(group, forwarded);
          } else {
            directPubsub.publish(
              _encodePubsubTarget(group, decoded.transportId),
              forwarded,
            );
          }
        } on FormatException {
          logger.warning('$scope Bad message');
          channel.sink.close(
            WebSocketStatus.invalidFramePayloadData,
            'Bad message',
          );
        }
      },
      onDone: () {
        unsubscribe();
        logger.info('$scope Disconnected');
      },
      onError: (error) {
        unsubscribe();
        logger.error('$scope Stream error (${error.runtimeType})');
        channel.sink.close(WebSocketStatus.internalServerError, 'Stream error');
      },
      cancelOnError: true,
    );
  });

  return wsHandler(request);
}

String _encodePubsubTarget(String group, String transportId) =>
    '$group/$transportId';
