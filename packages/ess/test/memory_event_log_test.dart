import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:test/test.dart';

void main() {
  final a = PublicKey.staticValue(1);
  final b = PublicKey.staticValue(2);
  late MemoryEventLog log;
  setUp(() => log = MemoryEventLog());

  StoredEvent event(int position, PublicKey actor, int sequence) => StoredEvent(
    position: position,
    id: EventId(actor, sequence),
    dep: Dvv.zero(),
    bytes: Uint8List.fromList([position]),
  );

  test('conflicting appends preserve the original event', () async {
    await log.save(event(0, a, 1));
    await expectLater(log.save(event(0, b, 1)), throwsException);
    await expectLater(log.save(event(2, b, 1)), throwsException);
    expect((await log.readPage(-1, 10)).data.single.id.actor, a);
  });

  test('pages resume after the last returned position', () async {
    await log.save(event(0, a, 1));
    await log.save(event(1, b, 1));
    final first = await log.readPage(-1, 1);
    expect(first.data.single.position, 0);
    expect(first.cursor, 0);
    final second = await log.readPage(first.cursor, 1);
    expect(second.data.single.position, 1);
    expect(second.cursor, 1);
    final end = await log.readPage(second.cursor, 1);
    expect(end.data, isEmpty);
    expect(end.cursor, second.cursor);
  });

  test(
    'replication limits the page after filtering by actor sequence',
    () async {
      await log.save(event(0, a, 1));
      await log.save(event(1, b, 1));
      await log.save(event(2, a, 2));
      await log.save(event(3, b, 2));
      final batch = await log.getReplicationEvents(Dvv({a: 1}), 2);
      expect(batch.map((e) => e.bytes.single), [1, 2]);
    },
  );

  test('saved history is isolated from mutable inputs and outputs', () async {
    final original = event(0, a, 1);
    await log.save(original);
    original.bytes[0] = 1;
    original.dep.value[b] = 1;
    final page = (await log.readPage(-1, 1)).data.single;
    expect(page.bytes, [0]);
    expect(page.dep.value, isEmpty);
    page.bytes[0] = 2;
    page.dep.value[b] = 2;
    final outgoing = (await log.getReplicationEvents(Dvv.zero(), 1)).single;
    expect(outgoing.bytes, [0]);
    expect(outgoing.dep.value, isEmpty);
    outgoing.bytes[0] = 3;
    outgoing.dep.value[b] = 3;
    final saved = (await log.readPage(-1, 1)).data.single;
    expect(saved.bytes, [0]);
    expect(saved.dep.value, isEmpty);
  });
}
