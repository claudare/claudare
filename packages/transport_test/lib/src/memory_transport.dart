import 'dart:async';

import 'package:id_generator/uuid.dart';
import 'package:transport/transport.dart';

import 'memory_peer_pair.dart';

/// An isolated discovery domain for in-memory transports.
class MemoryTransportNetwork {
  final _active = <String, MemoryTransport>{};

  /// Creates a transport that will discover other transports on this network.
  MemoryTransport createTransport({required String actor}) {
    if (actor.trim().isEmpty) {
      throw ArgumentError.value(actor, 'actor', 'Must be nonempty');
    }
    return MemoryTransport._(this, actor);
  }

  void _start(MemoryTransport transport) {
    if (_active.containsKey(transport.actor)) {
      throw StateError('Actor is already active');
    }
    _active[transport.actor] = transport;
  }

  void _discover(
    MemoryTransport transport,
    Set<Uuid4> renewed, {
    required bool advertise,
  }) {
    for (final peer in _active.values) {
      if (identical(peer, transport) ||
          !peer._discovering ||
          transport._connections.containsKey(peer.actor)) {
        continue;
      }
      if (renewed.contains(peer._own)) {
        _MemoryConnection(transport, peer);
      } else if (advertise && peer._allowed.contains(transport._own)) {
        _MemoryConnection(peer, transport);
      }
    }
  }

  void _remove(MemoryTransport transport) {
    if (identical(_active[transport.actor], transport)) {
      _active.remove(transport.actor);
    }
  }
}

/// A deterministic in-memory [Transport] for tests.
class MemoryTransport implements Transport {
  final MemoryTransportNetwork _network;

  /// Unique address within the test network.
  final String actor;

  final _peers = StreamController<CandidateConnection>();
  final _done = Completer<void>();
  bool _discovering = false;
  Uuid4? _own;
  Set<Uuid4> _allowed = {};
  final _connections = <String, _MemoryConnection>{};
  bool _started = false;
  bool _closed = false;
  Future<void>? _closing;

  MemoryTransport._(this._network, this.actor);

  @override
  Stream<CandidateConnection> get candidateConnections => _peers.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> enableDiscovery(
    Uuid4 ownDiscoveryId,
    Set<Uuid4> peerDiscoveryIds,
  ) async {
    if (!_started || _closed) throw StateError('Transport is not ready');
    final next = Set<Uuid4>.unmodifiable(peerDiscoveryIds);
    final advertise = !_discovering || _own != ownDiscoveryId;
    final renewed = advertise ? next : next.difference(_allowed);
    _own = ownDiscoveryId;
    _allowed = next;
    _discovering = true;
    _network._discover(this, renewed, advertise: advertise);
  }

  @override
  Future<void> disableDiscovery() async {
    _discovering = false;
  }

  @override
  Future<void> start() async {
    if (_started || _closed) {
      throw StateError('Transport cannot be started again');
    }
    _network._start(this);
    _started = true;
  }

  void _attach(MemoryTransport peer, _MemoryConnection connection) {
    _connections[peer.actor] = connection;
    _peers.add(connection.peerFor(this));
  }

  void _detach(MemoryTransport peer, _MemoryConnection connection) {
    if (identical(_connections[peer.actor], connection)) {
      _connections.remove(peer.actor);
    }
  }

  @override
  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _network._remove(this);
    final connections = _connections.values.toSet();
    _connections.clear();
    unawaited(_peers.close());
    return _closing = Future.wait(
      connections.map((connection) => connection.closeFrom(this)),
    ).then<void>((_) => _done.complete());
  }
}

class _MemoryConnection {
  final MemoryTransport first;
  final MemoryTransport second;
  late final CandidateConnection _firstPeer;
  late final CandidateConnection _secondPeer;

  _MemoryConnection(this.first, this.second) {
    final pair = createMemoryPeerPair(second._own!);
    _firstPeer = pair.first;
    _secondPeer = pair.second;
    first._attach(second, this);
    second._attach(first, this);
    unawaited(_firstPeer.channel.sink.done.then(_closed, onError: _failed));
    unawaited(_secondPeer.channel.sink.done.then(_closed, onError: _failed));
  }

  CandidateConnection peerFor(MemoryTransport transport) =>
      identical(transport, first) ? _firstPeer : _secondPeer;

  void _closed(Object? _) => _detach();

  void _failed(Object _, StackTrace _) => _detach();

  void _detach() {
    first._detach(second, this);
    second._detach(first, this);
  }

  Future<void> closeFrom(MemoryTransport transport) async {
    _detach();
    // The pair delivers remote closure after any queued records.
    try {
      await peerFor(transport).channel.sink.close();
    } on Exception {
      // The sink has already reported its failure.
    }
  }
}
