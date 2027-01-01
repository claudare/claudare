import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

class TestClock implements TimeProvider {
  DateTime _now = DateTime.utc(2026);
  final _timers = <TestTimer>[];

  @override
  DateTime now() => _now;

  Timer schedule(Duration delay, void Function() callback) {
    final timer = TestTimer(_now.add(delay), callback);
    _timers.add(timer);
    return timer;
  }

  int get activeTimers => _timers.where((timer) => timer.isActive).length;

  Future<void> elapse(Duration duration) async {
    final target = _now.add(duration);
    while (true) {
      _timers.removeWhere((timer) => !timer.isActive);
      _timers.sort((a, b) => a.at.compareTo(b.at));
      if (_timers.isEmpty || _timers.first.at.isAfter(target)) break;
      final timer = _timers.removeAt(0);
      _now = timer.at;
      timer.fire();
      await flushMessages();
    }
    _now = target;
    await flushMessages();
  }
}

class TestTimer implements Timer {
  final DateTime at;
  final void Function() callback;
  bool _active = true;
  int _tick = 0;

  TestTimer(this.at, this.callback);

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    _tick = 1;
    callback();
  }
}

Uuid4 device(String actor) => Uuid4.staticValue(actor.codeUnitAt(0));

class TestProxy {
  int _next = 0;
  final connections = <String, StreamChannel<Object?>>{};
  final sockets = <String, int>{};
  final sent = <ProxyClientMessage>[];
  Iterable<DirectMessage> get direct => sent
      .whereType<ProxyClientMessageDirect>()
      .map((message) => DirectMessage.codec.fromBinary(message.data));
  final _ids = <int, Uuid4>{};
  final _routes = <(String, int), StreamChannel<Object?>>{};
  Future<StreamChannel<Object?>> open(
    String url,
    Map<String, String> headers,
  ) async {
    final group = ProxyInit.fromHeaders(headers).group;
    final controller = StreamChannelController<Object?>();
    final server = controller.foreign;
    final socket = ++_next;
    void broadcast(ProxyServerMessage message) {
      for (final entry in _routes.entries) {
        if (entry.key.$1 == group && entry.key.$2 != socket) {
          entry.value.sink.add(ProxyServerMessage.codec.toBinary(message));
        }
      }
    }

    for (final key in _routes.keys) {
      if (key.$1 == group && _ids[key.$2] != null) {
        server.sink.add(
          ProxyServerMessage.codec.toBinary(
            ProxyServerMessageDiscovery(
              socketId: key.$2,
              discoveryId: _ids[key.$2]!,
            ),
          ),
        );
      }
    }
    _routes[(group, socket)] = server;
    server.stream.listen(
      (frame) {
        final m = ProxyClientMessage.codec.fromBinary(frame as Uint8List);
        sent.add(m);
        switch (m) {
          case ProxyClientMessageDiscovery(:final discoveryId):
            final actor = String.fromCharCode(discoveryId.bytes.last);
            sockets[actor] = socket;
            connections[actor] = server;
            _ids[socket] = discoveryId;
            broadcast(
              ProxyServerMessageDiscovery(
                socketId: socket,
                discoveryId: discoveryId,
              ),
            );
          case ProxyClientMessageWithdraw():
            _ids.remove(socket);
            broadcast(ProxyServerMessageWithdraw(socketId: socket));
          case ProxyClientMessageDirect(:final socketId, :final data):
            _routes[(group, socketId)]?.sink.add(
              ProxyServerMessage.codec.toBinary(
                ProxyServerMessageDirect(socketId: socket, data: data),
              ),
            );
          case ProxyClientMessageKeepalive():
            break;
        }
      },
      onDone: () {
        _routes.remove((group, socket));
        connections.removeWhere((_, value) => value == server);
        _ids.remove(socket);
        broadcast(ProxyServerMessageLeft(socketId: socket));
      },
    );
    return controller.local;
  }

  void injectRaw(String target, Object frame) =>
      connections[target]!.sink.add(frame);
}

class TestTransport {
  final peers = <CandidateConnection>[];
  final errors = <Object>[];
  final finished = Completer<void>();
  late final ProxyTransport transport;
  void Function(CandidateConnection)? onPeer;

  final String actor;
  TestTransport(
    TestProxy proxy,
    TestClock clock,
    this.actor, {
    String group = 'test',
    ProxyConnectionOpener? open,
    Logger logger = const NoopLogger(),
  }) {
    transport = ProxyTransport(
      config: ProxyTransportConfig(url: 'ws://unused', group: group),
      logger: logger,
      openConnection: open ?? proxy.open,
      timerFactory: clock.schedule,
    );
    unawaited(transport.done.catchError((Object error) => errors.add(error)));
    transport.candidateConnections.listen(
      (peer) {
        peers.add(peer);
        onPeer?.call(peer);
      },
      onError: errors.add,
      onDone: finished.complete,
    );
  }

  Future<void> start({bool dial = true}) async {
    await transport.start();
    if (dial) {
      await enable();
    } else {
      await transport.enableDiscovery(device(actor), {});
    }
  }

  Future<void> enable() => transport.enableDiscovery(device(actor), {
    device('a'),
    device('b'),
    device('c'),
  });
  Future<void> close() => transport.close();
}

Future<void> flushMessages() => Future<void>.delayed(Duration.zero);
