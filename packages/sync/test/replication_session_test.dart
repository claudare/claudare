import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/src/replication_session.dart';
import 'package:test/test.dart';

import 'echo_replicator.dart';

void main() {
  late StreamController<Uint8List> incoming;
  final echo = EchoReplicationFactory(const NoopLogger(), 'hello');
  late List<Uint8List> sent;

  ReplicationSessionContext<String> session([
    ReplicationSessionFactory<String>? factory,
  ]) {
    incoming = StreamController<Uint8List>();
    final outgoing = StreamController<Uint8List>();
    sent = [];
    outgoing.stream.listen(sent.add);
    return ReplicationSessionContext(
      peer: PublicKey.staticValue(1),
      channel: StreamChannel(incoming.stream, outgoing.sink),
      factory: factory ?? echo,
    );
  }

  test('a setup failure survives a cleanup failure', () async {
    final error = Exception('startup');
    final ctx = session(_FailingFactory(error));
    final result = expectLater(ctx.done, throwsA(same(error)));
    ctx.start();
    await result;
  });

  test('encoding failure closes the session without sending a frame', () async {
    final error = Exception('encode');
    final ctx = session(_FailingFactory(error));
    var cleaned = false;
    ctx.onClose(() => cleaned = true);
    ctx.listen((_) {});
    final result = expectLater(ctx.done, throwsA(same(error)));
    ctx.send('ping');
    await result;
    expect(cleaned, isTrue);
    expect(sent, isEmpty);
  });

  test('decoding failure closes the session before delivery', () async {
    final error = Exception('decode');
    final ctx = session(_FailingFactory(error));
    var cleaned = false;
    ctx.onClose(() => cleaned = true);
    ctx.listen(expectAsync1((_) {}, count: 0));
    final result = expectLater(ctx.done, throwsA(same(error)));
    incoming.add(Uint8List(0));
    await result;
    expect(cleaned, isTrue);
  });

  test('failure before listening preserves the first error', () async {
    final ctx = session();
    final error = Exception('startup');
    final result = expectLater(ctx.done, throwsA(same(error)));
    ctx.failure(error);
    ctx.failure(Exception('late'));
    await result;
  });

  test('stream errors reach done', () async {
    final ctx = session();
    final error = Exception('read');
    ctx.listen((_) {});
    incoming.addError(error);
    await expectLater(ctx.done, throwsA(same(error)));
  });

  test('async handler errors reach done', () async {
    final ctx = session();
    final error = Exception('handler');
    ctx.listen((_) async => throw error);
    incoming.add(echo.codec.toBinary('ping'));
    await expectLater(ctx.done, throwsA(same(error)));
  });

  test('guard reports synchronous throws through done', () async {
    final ctx = session();
    final error = Exception('guarded action');
    final result = expectLater(ctx.done, throwsA(same(error)));

    await ctx.guard(() => throw error);

    expect(ctx.closed, isTrue);
    await result;
  });

  test('sequential delivery waits for the previous handler', () async {
    final ctx = session();
    final gate = Completer<void>();
    final seen = <String>[];
    ctx.listen((message) async {
      seen.add(message);
      await gate.future;
    }, sequential: true);
    incoming.add(echo.codec.toBinary('first'));
    incoming.add(echo.codec.toBinary('second'));
    await pumpEventQueue();
    expect(seen, ['first']);
    gate.complete();
    await incoming.close();
    await ctx.done;
    expect(seen, ['first', 'second']);
  });

  test('repeated closure awaits cleanup once and ignores sends', () async {
    final ctx = session();
    var calls = 0;
    ctx.listen((_) {});
    ctx.onClose(() async {
      await Future<void>.delayed(Duration.zero);
      calls++;
    });
    ctx.close();
    ctx.close();
    ctx.send('late');
    await ctx.done;
    expect(calls, 1);
    expect(sent, isEmpty);
  });

  test('echo replies to pings and ignores pongs', () async {
    final ctx = session();
    ctx.start();
    incoming.add(echo.codec.toBinary('ping'));
    incoming.add(echo.codec.toBinary('pong "hello"'));
    await incoming.close();
    await ctx.done;
    expect(sent.map(echo.codec.fromBinary), ['hello', 'pong "ping"']);
  });

  test('a second onClose registration throws', () async {
    final ctx = session();
    ctx.onClose(() {});
    expect(() => ctx.onClose(() {}), throwsStateError);
    ctx.close();
    await ctx.done;
  });
}

class _FailingFactory implements ReplicationSessionFactory<String> {
  final Exception error;

  @override
  late final codec = BinaryCodec<String>(
    encode: (_, _) => throw error,
    decode: (_) => throw error,
  );

  new(this.error);

  @override
  String get name => 'failing';

  @override
  void create(ctx) {
    ctx.onClose(() => throw Exception('cleanup'));
    throw error;
  }
}
