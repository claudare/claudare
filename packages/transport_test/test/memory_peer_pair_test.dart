import 'dart:async';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transport_test/transport_test.dart';

void main() {
  test('pair assigns remote actors and exchanges ordered messages', () async {
    final pair = createMemoryPeerPair(
      firstActor: 'first',
      secondActor: 'second',
    );
    final firstMessages = <Uint8List>[];
    final secondMessages = <Uint8List>[];
    pair.first.channel.stream.listen(firstMessages.add);
    pair.second.channel.stream.listen(secondMessages.add);

    pair.first.channel.sink.add(Uint8List(0));
    pair.first.channel.sink.add(Uint8List.fromList([1]));
    pair.second.channel.sink.add(Uint8List.fromList([255]));
    await _flush();

    expect(pair.first.actor, 'second');
    expect(pair.second.actor, 'first');
    expect(firstMessages, [
      [255],
    ]);
    expect(secondMessages, [
      [],
      [1],
    ]);
  });

  test('closing one endpoint closes both directions', () async {
    final pair = createMemoryPeerPair(
      firstActor: 'first',
      secondActor: 'second',
    );
    final firstDone = Completer<void>();
    final secondDone = Completer<void>();
    pair.first.channel.stream.listen(null, onDone: firstDone.complete);
    pair.second.channel.stream.listen(null, onDone: secondDone.complete);

    await pair.first.channel.sink.close();

    await Future.wait([firstDone.future, secondDone.future]);
    await pair.second.channel.sink.done;
  });
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);
