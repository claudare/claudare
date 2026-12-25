import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';

import 'sync_test_utils.dart';

void main() {
  test('both peers pull bytes for replicated command metadata', () async {
    final firstEvents = MemoryEventStore(eventFetchPageSize: 1);
    final secondEvents = MemoryEventStore(eventFetchPageSize: 1);
    final firstBlobs = MemoryBlobStore();
    final secondBlobs = MemoryBlobStore();
    final commands = InMemoryCommandReplication(
      store1: firstEvents,
      store2: secondEvents,
      logger: const NoopLogger(),
    );
    final channel = StreamChannelController<Uint8List>();
    final first = ReplicationSessionContext(
      peer: PublicKey.staticValue(2),
      channel: channel.local,
      factory: BlobReplicationFactory(
        eventStore: firstEvents,
        blobStore: firstBlobs,
      ),
    );
    final second = ReplicationSessionContext(
      peer: PublicKey.staticValue(1),
      channel: channel.foreign,
      factory: BlobReplicationFactory(
        eventStore: secondEvents,
        blobStore: secondBlobs,
      ),
    );
    first.start();
    second.start();
    addTearDown(() async {
      commands.close();
      first.close();
      second.close();
      await Future.wait([commands.done, first.done, second.done]);
    });
    await firstBlobs.save('left', Uint8List.fromList([1]));
    await secondBlobs.save('right', Uint8List.fromList([2]));
    final leftReceived = secondBlobs.availableBlobs.first;
    final rightReceived = firstBlobs.availableBlobs.first;
    await Future.wait([
      firstEvents.addStoredCommand(
        _command(1, [const BlobCreated(blobId: 'left')], actor: 'left'),
      ),
      secondEvents.addStoredCommand(
        _command(1, [const BlobCreated(blobId: 'right')], actor: 'right'),
      ),
    ]);
    expect(await leftReceived, 'left');
    expect(await rightReceived, 'right');
    expect(await secondBlobs.get('left'), [1]);
    expect(await firstBlobs.get('right'), [2]);
  });

  test('requests missing live blobs in log order across holes', () async {
    final h = _Session();
    await h.blobs.save('local', Uint8List(0));
    await h.append(const [
      BlobCreated(blobId: 'gone'),
      BlobCreated(blobId: 'local'),
      BlobCreated(blobId: 'first'),
      BlobCreated(blobId: 'second'),
    ]);
    await h.append(const [BlobDeleted(blobId: 'gone')]);
    await h.start();
    expect(h.requests, ['first']);
    h.respond('first');
    await flushMessages();
    expect(h.requests, ['first', 'second']);
  });

  test('missing bytes are retried after later blobs are saved', () async {
    final h = _Session();
    await h.append(const [BlobCreated(blobId: 'first')]);
    await h.start();
    await h.append(const [BlobCreated(blobId: 'second')]);
    expect(h.requests, ['first']);
    h.send(const BlobReplicationMessageMissing(blobId: 'first'));
    await flushMessages();
    expect(h.requests, ['first', 'second']);
    h.respond('second');
    await flushMessages();
    expect(await h.blobs.get('second'), [1]);
    await h.clock.elapse(SyncDefaults.blobRetryInterval);
    expect(h.requests, ['first', 'second', 'first']);
    h.respond('first');
    await flushMessages();
    expect(h.clock.activeTimers, 0);
  });

  test('discards a response after its blob was deleted', () async {
    final h = _Session();
    await h.append(const [BlobCreated(blobId: 'id')]);
    await h.start();
    expect(h.requests, ['id']);
    await h.append(const [BlobDeleted(blobId: 'id')]);
    h.respond('id');
    await flushMessages();
    expect(await h.blobs.get('id'), isNull);
  });

  test('deletion during a download save removes stale bytes', () async {
    final bytes = _BlockingSave();
    final h = _Session(bytes);
    await h.append(const [BlobCreated(blobId: 'id')]);
    await h.start();
    h.respond('id');
    await bytes.started.future;
    await h.append(const [BlobDeleted(blobId: 'id')]);
    bytes.resume.complete();
    await flushMessages();
    expect(await bytes.get('id'), isNull);
  });
}

StoredCommand _command(
  int sequence,
  List<BlobMetadata> blobs, {
  String actor = 'writer',
}) => StoredCommand(
  blobs: blobs,
  commandId: CommandId(actor, sequence),
  dependency: CommandDependency(),
  occuredAt: DateTime.utc(2026),
  events: [
    StoredCommandEvent(
      streamPath: 'notes',
      encodedEvent: EncodedEvent(kind: 'note', bytes: Uint8List(0)),
      occuredAt: DateTime.utc(2026),
    ),
  ],
);

class _Session {
  static final _codec = BlobReplicationMessageCodec();

  final channel = StreamChannelController<Uint8List>();
  final events = MemoryEventStore();
  final MemoryBlobStore blobs;
  final clock = TestClock();
  final requests = <String>[];
  int sequence = 0;

  _Session([MemoryBlobStore? blobs]) : blobs = blobs ?? MemoryBlobStore();

  Future<void> start() async {
    final ctx = ReplicationSessionContext(
      peer: PublicKey.staticValue(1),
      channel: channel.local,
      factory: BlobReplicationFactory(
        eventStore: events,
        blobStore: blobs,
        timerFactory: clock.schedule,
      ),
    );
    final sub = channel.foreign.stream.listen(
      (data) => requests.add(
        (_codec.fromBinary(data) as BlobReplicationMessageRequest).blobId,
      ),
    );
    ctx.start();
    addTearDown(() async {
      ctx.close();
      await ctx.done;
      await sub.cancel();
    });
    await flushMessages();
  }

  Future<void> append(List<BlobMetadata> blobs) async {
    await events.addStoredCommand(_command(++sequence, blobs));
  }

  void send(BlobReplicationMessage message) =>
      channel.foreign.sink.add(_codec.toBinary(message));

  void respond(String id) => send(
    BlobReplicationMessageData(blobId: id, bytes: Uint8List.fromList([1])),
  );
}

class _BlockingSave extends MemoryBlobStore {
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> save(String blobId, Uint8List data) async {
    started.complete();
    await resume.future;
    await super.save(blobId, data);
  }
}
