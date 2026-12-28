import 'dart:async';

import 'package:id_generator/uuid.dart';
import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';

/// Controllable transport with no sockets or timers.
class TestTransport implements Transport {
  final discovery = StreamController<CandidateConnection>();
  Future<void> Function()? onStart;
  void Function()? onClose;
  int starts = 0;
  bool closed = false;

  final _own = Completer<Uuid4>();
  void connect(TestTransport other) {
    unawaited(_connect(other));
  }

  Future<void> _connect(TestTransport other) async {
    final pair = createMemoryPeerPair(
      await _own.future,
      await other._own.future,
    );
    discovery.add(pair.first);
    other.discovery.add(pair.second);
  }

  @override
  Stream<CandidateConnection> get candidateConnections => discovery.stream;

  @override
  Future<void> get done => discovery.done;

  @override
  Future<void> enableDiscovery(
    Uuid4 ownDiscoveryId,
    List<Uuid4> peerDiscoveryIds,
  ) async {
    if (!_own.isCompleted) _own.complete(ownDiscoveryId);
  }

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
