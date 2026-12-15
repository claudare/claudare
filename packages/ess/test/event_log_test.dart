import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:test/test.dart';

void main() {
  for (final backend in <String, Future<EventLog> Function()>{
    'memory': () async => MemoryEventLog(),
    'SQLite': () async {
      final database = IsolateSqlite();
      await database.openInMemory();
      final log = SqliteEventLog(database, name: 'ess');
      addTearDown(log.close);
      await log.migrate();
      return log;
    },
  }.entries) {
    group(backend.key, () => _eventLogTests(backend.value));
  }

  test('SQLite resumes the log after reopening and migrating', () async {
    final path = SqliteHelpers.tempDbPath();
    addTearDown(() => SqliteHelpers.deleteDatabaseFiles(path));
    final database = IsolateSqlite();
    await database.open(path);
    final log = SqliteEventLog(database, name: 'ess');
    final actor = PublicKey.staticValue(1);
    try {
      await log.migrate();
      await log.save(event(0, actor, 1));
    } finally {
      await log.close();
    }

    final reopenedDatabase = IsolateSqlite();
    await reopenedDatabase.open(path);
    final reopened = SqliteEventLog(reopenedDatabase, name: 'ess');
    addTearDown(reopened.close);
    await reopened.migrate();
    expect((await reopened.readPage(-1, 1)).data.single.id.actor, actor);
    final cursor = (await reopened.readPage(-1, 1)).cursor;
    await reopened.save(event(1, actor, 2));
    expect((await reopened.readPage(cursor, 1)).data.single.id.sequence, 2);
  });
}

void _eventLogTests(Future<EventLog> Function() create) {
  final a = PublicKey.staticValue(1);
  final b = PublicKey.staticValue(2);
  late EventLog log;
  setUp(() async {
    log = await create();
  });

  for (final sequence in [0, -1]) {
    test('rejects sequence $sequence without appending an event', () async {
      await expectLater(log.save(event(0, a, sequence)), throwsException);
      await log.save(event(0, a, 1));
      expect((await log.readPage(-1, 1)).data.single.id.sequence, 1);
    });
  }

  test('rejects a repeated actor and sequence at a new position', () async {
    await log.save(event(0, a, 1));
    await expectLater(
      log.save(event(1, PublicKey.staticValue(1), 1)),
      throwsException,
    );
    await log.save(event(1, b, 1));
    expect((await log.readPage(-1, 2)).data.map((e) => e.id.actor), [a, b]);
  });

  test('pages resume after the last returned position', () async {
    await log.save(event(0, a, 1));
    await log.save(event(1, b, 1));
    final first = await log.readPage(-1, 1);
    expect(first.data.single.position, first.cursor);
    expect(first.cursor, greaterThan(-1));
    final second = await log.readPage(first.cursor, 1);
    expect(second.data.single.position, second.cursor);
    expect(second.cursor, greaterThan(first.cursor));
    final end = await log.readPage(second.cursor, 1);
    expect(end.data, isEmpty);
    expect(end.cursor, second.cursor);
  });

  test('reset clears the log and permits reusing event IDs', () async {
    final firstPosition = await log.save(event(0, a, 1));
    await log.save(event(1, b, 1));

    await log.reset();

    expect((await log.readPage(-1, 2)).data, isEmpty);
    expect(await log.getReplicationEvents(Dvv.zero(), 2), isEmpty);
    expect(await log.save(event(2, a, 1)), firstPosition);
    expect((await log.readPage(-1, 2)).data.single.bytes, [2]);
  });

  test(
    'replication limits the page after filtering by actor sequence',
    () async {
      final c = PublicKey.staticValue(3);
      await log.save(event(0, a, 1));
      await log.save(event(1, b, 1));
      await log.save(event(2, a, 2));
      await log.save(event(3, b, 2));
      await log.save(event(4, c, 1));
      await log.save(event(5, b, 3));
      await log.save(event(6, a, 3));
      final batch = await log.getReplicationEvents(Dvv({a: 1, b: 2}), 3);
      expect(batch.map((e) => e.bytes.single), [2, 4, 5]);
    },
  );

  test('saved history is isolated from mutable inputs and outputs', () async {
    final original = event(0, a, 1);
    original.dep.setSequence(b, 5);
    await log.save(original);
    original.bytes[0] = 1;
    original.dep.value[b] = 1;
    final page = (await log.readPage(-1, 1)).data.single;
    expect(page.bytes, [0]);
    expect(page.dep, Dvv({b: 5}));
    page.bytes[0] = 2;
    page.dep.value[b] = 2;
    final outgoing = (await log.getReplicationEvents(Dvv.zero(), 1)).single;
    expect(outgoing.bytes, [0]);
    expect(outgoing.id.actor, a);
    expect(outgoing.id.sequence, 1);
    expect(outgoing.dep, Dvv({b: 5}));
    outgoing.bytes[0] = 3;
    outgoing.dep.value[b] = 3;
    final saved = (await log.readPage(-1, 1)).data.single;
    expect(saved.bytes, [0]);
    expect(saved.dep, Dvv({b: 5}));
  });
}

ReplicatedEvent event(int payload, PublicKey actor, int sequence) =>
    ReplicatedEvent(
      id: EventId(actor, sequence),
      dep: Dvv.zero(),
      bytes: Uint8List.fromList([payload]),
    );
