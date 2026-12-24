import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:transport_proxy/transport_proxy.dart';
// ignore: depend_on_referenced_packages
import 'package:web_socket_channel/io.dart';

Future<void> main() async {
  final baseUrl = Uri.parse(
    'ws://localhost:${Platform.environment['PORT'] ?? '7000'}/',
  );
  final logger = ConsoleLogger(name: 'proxy.e2e', minimumLevel: LogLevel.info);
  try {
    logger.info('Connecting to $baseUrl');
    await Future.wait([
      runClient(baseUrl, 'a', 'b', 'Wazzap B', logger),
      runClient(baseUrl, 'b', 'a', 'Nothin', logger),
    ]);
  } finally {
    await logger.close();
  }
}

Future<void> runClient(
  Uri baseUrl,
  String thisActor,
  String peerActor,
  String data,
  Logger logger,
) async {
  final channel = IOWebSocketChannel.connect(
    baseUrl,
    headers: ProxyInit(transportId: thisActor, group: 'test').toHeaders(),
  );
  Timer? timer;
  try {
    await channel.ready;
    logger.info('[$thisActor] connected');
    timer = Timer.periodic(const Duration(seconds: 3), (_) {
      channel.sink.add(
        jsonEncode(
          ProxyMessageData(
            transportId: peerActor,
            connectionId: 'test',
            data: base64Encode(utf8.encode(data)),
          ).toJson(),
        ),
      );
    });
    await for (final message in channel.stream) {
      final decoded = ProxyMessage.fromJson(
        jsonDecode(message as String) as Map<String, dynamic>,
      );
      if (decoded is ProxyMessageData) {
        logger.info(
          '[$thisActor] received message from ${decoded.transportId}',
        );
      }
    }
  } finally {
    timer?.cancel();
    await channel.sink.close();
    logger.info('[$thisActor] disconnected');
  }
}
