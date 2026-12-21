import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/src/replication_session.dart';
import 'package:test/test.dart';

import 'echo_replicator.dart';

void main() {
  late StreamController<Uint8List> incoming;
  late ReplicationSessionContext ctx;
  late List<String> sent;

  setUp(() {
    incoming = StreamController<Uint8List>();
    final outgoing = StreamController<Uint8List>();
    sent = [];
    outgoing.stream.listen((data) => sent.add(utf8.decode(data)));
    ctx = ReplicationSessionContext(
      peer: PublicKey.staticValue(1),
      channel: StreamChannel(incoming.stream, outgoing.sink),
    );
  });

  test('a setup failure survives a cleanup failure', () async {
    final error = Exception('startup');
    final result = expectLater(ctx.done, throwsA(same(error)));
    ctx.start(_FailingFactory(error));
    await result;
  });

  test('failure before listening preserves the first error', () async {
    final error = Exception('startup');
    final result = expectLater(ctx.done, throwsA(same(error)));
    ctx.failure(error);
    ctx.failure(Exception('late'));
    await result;
  });

  test('stream errors reach done', () async {
    final error = Exception('read');
    ctx.listen((_) {});
    incoming.addError(error);
    await expectLater(ctx.done, throwsA(same(error)));
  });

  test('async handler errors reach done', () async {
    final error = Exception('handler');
    ctx.listen((_) async => throw error);
    incoming.add(Uint8List(0));
    await expectLater(ctx.done, throwsA(same(error)));
  });

  test('guard reports synchronous throws through done', () async {
    final error = Exception('guarded action');
    final result = expectLater(ctx.done, throwsA(same(error)));

    await ctx.guard(() => throw error);

    expect(ctx.closed, isTrue);
    await result;
  });

  test('sequential delivery waits for the previous handler', () async {
    final gate = Completer<void>();
    final seen = <int>[];
    ctx.listen((data) async {
      seen.add(data.single);
      await gate.future;
    }, sequential: true);
    incoming.add(Uint8List.fromList([1]));
    incoming.add(Uint8List.fromList([2]));
    await pumpEventQueue();
    expect(seen, [1]);
    gate.complete();
    await incoming.close();
    await ctx.done;
    expect(seen, [1, 2]);
  });

  test('repeated closure awaits cleanup once and ignores sends', () async {
    var calls = 0;
    ctx.listen((_) {});
    ctx.onClose(() async {
      await Future<void>.delayed(Duration.zero);
      calls++;
    });
    ctx.close();
    ctx.close();
    ctx.send(utf8.encode('late'));
    await ctx.done;
    expect(calls, 1);
    expect(sent, isEmpty);
  });

  test('echo replies to pings and ignores pongs', () async {
    ctx.start(EchoReplicationFactory(const NoopLogger(), 'hello'));
    incoming.add(utf8.encode('ping'));
    incoming.add(utf8.encode('pong "hello"'));
    await incoming.close();
    await ctx.done;
    expect(sent, ['hello', 'pong "ping"']);
  });

  test('a second onClose registration throws', () async {
    ctx.onClose(() {});
    expect(() => ctx.onClose(() {}), throwsStateError);
    ctx.close();
    await ctx.done;
  });
}

class _FailingFactory implements ReplicationSessionFactory {
  final Exception error;

  new(this.error);

  @override
  String get name => 'failing';

  @override
  void create(ReplicationSessionContext ctx) {
    ctx.onClose(() => throw Exception('cleanup'));
    throw error;
  }
}
