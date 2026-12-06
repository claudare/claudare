import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:test/test.dart';

class _Codec implements EventCodec<String> {
  @override
  String decode(Uint8List bytes) => String.fromCharCodes(bytes);

  @override
  Uint8List encode(String event) => Uint8List.fromList(event.codeUnits);
}

class _Factory implements StateFactory<String, _State> {
  String? rejected;

  @override
  Future<_State> create() async => _State(this);
}

class _State implements State<String> {
  final _Factory factory;
  final events = <EventEnvelope<String>>[];
  _State(this.factory);

  @override
  Future<void> apply(EventEnvelope<String> event) async {
    await Future<void>.delayed(Duration.zero);
    if (event.event == factory.rejected) {
      throw Exception('Rejected');
    }
    events.add(event);
  }
}

class _CountingLog extends MemoryEventLog {
  int reads = 0;

  @override
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize) {
    reads++;
    return super.readPage(cursor, pageSize);
  }
}

class _FailingLog extends MemoryEventLog {
  bool rejectSave = false;
  bool rejectReset = false;

  @override
  Future<int> save(ReplicatedEvent event) async {
    if (rejectSave) throw Exception('Save failed');
    return super.save(event);
  }

  @override
  Future<void> reset() async {
    if (rejectReset) throw Exception('Reset failed');
    await super.reset();
  }
}

class _CandidateLog extends MemoryEventLog {
  final candidates = <ReplicatedEvent>[];

  @override
  Future<List<ReplicatedEvent>> getReplicationEvents(
    Dvv fromDvv,
    int pageSize,
  ) async => candidates.take(pageSize).toList();
}

void main() {
  final local = PublicKey.staticValue(1);
  final remote = PublicKey.staticValue(2);
  final codec = _Codec();
  late MemoryEventLog store;
  late _Factory factory;
  Ess<String, _State> open() =>
      Ess(store: store, actor: local, factory: factory, codec: codec);
  late Ess<String, _State> ess;
  ReplicatedEvent peer(int sequence, [Dvv? dep]) => ReplicatedEvent(
    id: EventId(remote, sequence),
    dep: dep ?? Dvv.zero(),
    bytes: codec.encode('peer'),
  );
  setUp(() {
    store = MemoryEventLog();
    factory = _Factory();
    ess = open();
  });

  test(
    'local appends preserve dependency snapshots across reopening',
    () async {
      await ess.add('one');
      await ess.add('two');
      ess = open();
      await ess.add('three');
      expect((await store.readPage(-1, 10)).data.map((e) => e.id.sequence), [
        1,
        2,
        3,
      ]);
      expect(
        (await store.readPage(
          -1,
          10,
        )).data.map((e) => e.dep.getSequence(local)),
        [0, 1, 2],
      );
      ess.currentDvv.value.clear();
      expect(ess.currentDvv.getSequence(local), 3);
    },
  );

  test('a reopened store accepts a peer event depending on its log', () async {
    await ess.add('one');
    ess = open();
    await ess.addReplicatedEvent(peer(1, Dvv({local: 1})));
    final reopened = open();
    final LocalEss<String, _State> localEss = reopened;
    final state = await localEss.latest();
    final event = state.events.last;
    expect(event.event, 'peer');
    expect(event.id.actor, remote);
    expect(event.id.sequence, 1);
    expect(event.dep, Dvv({local: 1}));
    expect(reopened.currentDvv, Dvv({local: 1, remote: 1}));
  });

  test('concurrent latest calls replay each event once', () async {
    await ess.add('one');
    ess = open();
    final states = await Future.wait([ess.latest(), ess.latest()]);
    for (final state in states) {
      expect(state.events, hasLength(1));
    }
  });

  test('initialized state serves reads and writes without replay', () async {
    final log = _CountingLog();
    store = log;
    ess = open();
    await ess.latest();
    await ess.add('one');
    await ess.addReplicatedEvent(peer(1));
    expect((await ess.latest()).events.map((e) => e.event), ['one', 'peer']);
    expect(log.reads, 1);
  });

  test('failed initialization retries from an empty state', () async {
    await ess.add('one');
    await ess.add('two');
    ess = open();
    factory.rejected = 'two';
    await expectLater(ess.latest(), throwsException);
    expect(ess.currentDvv, Dvv.zero());
    factory.rejected = null;
    expect((await ess.latest()).events.map((e) => e.event), ['one', 'two']);
  });

  test('causally inapplicable peer events leave the log unchanged', () async {
    await ess.addReplicatedEvent(peer(1));
    for (final event in [
      peer(1),
      peer(3),
      peer(2, Dvv({local: 1})),
    ]) {
      await expectLater(ess.addReplicatedEvent(event), throwsException);
      expect((await store.readPage(-1, 10)).data, hasLength(1));
    }
  });

  test('state rejection keeps the peer event out of storage', () async {
    factory.rejected = 'peer';
    await expectLater(ess.addReplicatedEvent(peer(1)), throwsException);
    expect((await store.readPage(-1, 10)).data, isEmpty);
    expect(ess.currentDvv, Dvv.zero());
  });

  test('a rejected local event leaves the log unchanged', () async {
    factory.rejected = 'two';
    await expectLater(ess.add('two'), throwsException);
    expect((await ess.latest()).events, isEmpty);
    expect(ess.currentDvv, Dvv.zero());
    expect((await store.readPage(-1, 10)).data, isEmpty);
  });

  test('a failed peer save recovers the committed state', () async {
    final failing = _FailingLog();
    store = failing;
    ess = open();
    await ess.add('one');
    failing.rejectSave = true;
    await expectLater(ess.addReplicatedEvent(peer(1)), throwsException);
    expect((await ess.latest()).events.single.event, 'one');
    expect(ess.currentDvv, Dvv({local: 1}));
  });

  test('a failed local save leaves committed state visible', () async {
    final failing = _FailingLog();
    store = failing;
    ess = open();
    await ess.add('one');
    final published = await ess.latest();
    final notifications = <void>[];
    final subscription = ess.changes.listen(notifications.add);
    failing.rejectSave = true;
    await expectLater(ess.add('two'), throwsException);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, isEmpty);
    await subscription.cancel();
    final recovered = await ess.latest();
    expect(recovered, isNot(same(published)));
    expect(recovered.events.map((e) => e.event), ['one']);
    expect(ess.currentDvv, Dvv({local: 1}));
    expect((await store.readPage(-1, 10)).data, hasLength(1));
  });

  test('reset clears state and history after pending writes', () async {
    await ess.addReplicatedEvent(peer(1));
    final pending = ess.add('before reset');
    final reset = ess.reset();
    final latest = ess.latest();
    await pending;
    await reset;

    expect((await latest).events, isEmpty);
    expect(ess.currentDvv, Dvv.zero());
    expect(await ess.getEventsToReplicate(Dvv.zero()), isEmpty);
    await ess.add('after reset');
    final event = (await ess.latest()).events.single;
    expect(event.id.sequence, 1);
    expect(event.dep, Dvv.zero());
  });

  test('reset emits a state change without triggering replication', () async {
    await ess.add('one');
    final changes = <void>[];
    final replicationChanges = <void>[];
    addTearDown(ess.changes.listen(changes.add).cancel);
    addTearDown(ess.replicationChanges.listen(replicationChanges.add).cancel);

    await ess.reset();
    await Future<void>.delayed(Duration.zero);

    expect(changes, hasLength(1));
    expect(replicationChanges, isEmpty);
  });

  test('a failed reset leaves committed state visible', () async {
    final log = _FailingLog();
    store = log;
    ess = open();
    await ess.add('one');
    log.rejectReset = true;

    await expectLater(ess.reset(), throwsException);

    expect((await ess.latest()).events.single.event, 'one');
    expect(ess.currentDvv, Dvv({local: 1}));
  });

  test('an empty candidate page produces an empty batch', () async {
    expect(await ess.getEventsToReplicate(Dvv.zero()), isEmpty);
  });

  test(
    'outgoing batches advance dependencies only for included events',
    () async {
      final from = Dvv.zero();
      final first = peer(1);
      final second = peer(2, Dvv({remote: 1}));
      final log = _CandidateLog();
      store = log;
      ess = open();
      log.candidates.addAll([
        peer(3),
        first,
        peer(2, Dvv({local: 1})),
        second,
      ]);
      expect(await ess.getEventsToReplicate(from), [first, second]);
      expect(from, Dvv.zero());
    },
  );
}
