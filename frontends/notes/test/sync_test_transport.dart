import 'dart:async';

import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';

/// Controllable transport with no sockets or timers.
class TestTransport implements Transport {
  final discovery = StreamController<CandidateConnection>();
  Future<void> Function()? onStart;
  void Function()? onClose;
  int starts = 0;
  bool closed = false;

  void connect(TestTransport other) {
    final pair = createMemoryPeerPair();
    discovery.add(pair.first);
    other.discovery.add(pair.second);
  }

  @override
  Stream<CandidateConnection> get candidateConnections => discovery.stream;

  @override
  Future<void> get done => discovery.done;

  @override
  Future<void> enableDiscovery() async {}

  @override
  Future<void> disableDiscovery() async {}

  @override
  Future<void> start() async {
    starts++;
    await onStart?.call();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    onClose?.call();
    await discovery.close();
  }
}
