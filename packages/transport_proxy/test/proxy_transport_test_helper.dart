import 'dart:async';
import 'dart:convert';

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
  final _routes = <(String, int), StreamChannel<Object?>>{};
  final sockets = <String, int>{};
  final connections = <String, StreamChannel<Object?>>{};
  final groups = <String, String>{};
  final sent = <ProxyMessage>[];

  Future<StreamChannel<Object?>> open(
    String url,
    Map<String, String> headers,
  ) async {
    final init = ProxyInit.fromHeaders(headers);
    final controller = StreamChannelController<Object?>();
    final server = controller.foreign;
    final socket = ++_next;
    String? actor;
    server.stream.listen(
      (frame) {
        final envelope = ProxyMessage.fromJson(
          jsonDecode(frame as String) as Map<String, dynamic>,
        );
        sent.add(envelope);
        final rewritten = jsonEncode(envelope.toJson(senderSocket: socket));
        if (envelope is ProxyMessageDiscovery) {
          if (actor == null) {
            actor = String.fromCharCode(
              Uuid4.fromString(envelope.discoveryId).bytes.last,
            );
            for (final entry in connections.entries) {
              if (groups[entry.key] != init.group) continue;
              final announcement = ProxyMessageDiscovery(
                discoveryId: device(entry.key).toString(),
                socketId: sockets[entry.key],
              );
              server.sink.add(jsonEncode(announcement.toJson()));
            }
            connections[actor!] = server;
            sockets[actor!] = socket;
            groups[actor!] = init.group;
            _routes[(init.group, socket)] = server;
          }
          for (final entry in connections.entries) {
            if (groups[entry.key] == init.group) {
              entry.value.sink.add(rewritten);
            }
          }
        } else if (envelope is ProxyDirectMessage) {
          _routes[(init.group, envelope.socketId)]?.sink.add(rewritten);
        }
      },
      onDone: () {
        _routes.remove((init.group, socket));
        if (identical(connections[actor], server)) {
          connections.remove(actor);
          groups.remove(actor);
        }
      },
    );
    return controller.local;
  }

  void injectRaw(String target, Object? frame) =>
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

  Future<void> start() async {
    await transport.start();
    await enable();
  }

  Future<void> enable() => transport.enableDiscovery(
    device(actor),
    ['a', 'b', 'c'].map(device).toList(),
  );
  Future<void> close() => transport.close();
}

Future<void> flushMessages() => Future<void>.delayed(Duration.zero);
