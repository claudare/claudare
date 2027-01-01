import 'dart:async';
import 'dart:io';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  test(
    'failed default connection reports failure without waiting for a channel',
    () async {
      final client = _Client();
      final transport = _transport(client);
      final starting = transport.start();
      final failed = expectLater(starting, throwsA(isA<HttpException>()));
      client.request.completeError(const HttpException('offline'));
      await failed.timeout(const Duration(seconds: 1));
      expect(client.forcedCloses, 1);
    },
  );

  test('closing aborts the default pending HTTP connection', () async {
    final client = _Client();
    final transport = _transport(client);
    final starting = transport.start();
    final failed = expectLater(starting, throwsA(isA<HttpException>()));
    await transport.close().timeout(const Duration(seconds: 1));
    await failed.timeout(const Duration(seconds: 1));
    expect(client.forcedCloses, 1);
  });
}

ProxyTransport _transport(_Client client) {
  final transport = ProxyTransport(
    config: ProxyTransportConfig(url: 'ws://unused', group: 'notes'),
    logger: const NoopLogger(),
    createHttpClient: () => client,
  );
  final subscription = transport.candidateConnections.listen((_) {});
  addTearDown(subscription.cancel);
  addTearDown(transport.close);
  return transport;
}

class _Client implements HttpClient {
  final request = Completer<HttpClientRequest>();
  int forcedCloses = 0;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => request.future;

  @override
  void close({bool force = false}) {
    if (force) forcedCloses++;
    if (!request.isCompleted) {
      request.completeError(const HttpException('connection aborted'));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
