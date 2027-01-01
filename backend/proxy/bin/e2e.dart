import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:transport_proxy/transport_proxy.dart';

Future<void> main() async {
  final baseUrl = Uri.parse(
    'ws://localhost:${Platform.environment['PORT'] ?? '7000'}/',
  );
  final logger = ConsoleLogger(name: 'proxy.e2e', minimumLevel: LogLevel.info);
  try {
    logger.info('Connecting to $baseUrl');
    await Future.wait([
      runClient(baseUrl, 1, 2, 'Wazzap B', logger),
      runClient(baseUrl, 2, 1, 'Nothin', logger),
    ]);
  } finally {
    await logger.close();
  }
}

Future<void> runClient(
  Uri baseUrl,
  int thisActor,
  int peerActor,
  String data,
  Logger logger,
) async {
  final transport = ProxyTransport(
    config: ProxyTransportConfig(url: baseUrl.toString(), group: 'test'),
    logger: logger,
  );
  transport.candidateConnections.listen((peer) {
    final timer = Timer.periodic(const Duration(seconds: 3), (_) {
      peer.channel.sink.add(utf8.encode(data));
    });
    peer.channel.stream.listen((_) {
      logger.info('[$thisActor] received message from $peerActor');
    }, onDone: timer.cancel);
  });
  try {
    await transport.start();
    await transport.enableDiscovery(Uuid4.staticValue(thisActor), {
      Uuid4.staticValue(peerActor),
    });
    await transport.done;
  } finally {
    await transport.close();
  }
}
