import 'dart:typed_data';

import 'package:cqrs/cqrs.dart';
import 'package:cqrs/cqrs_test_utils.dart';
import 'package:cqrs/src/cqrs/command/command_changes.dart';
import 'package:cqrs/src/cqrs/event/event_append.dart';
import 'package:test/test.dart';

void main() {
  for (final backend in eventStoreTestBackends) {
    group('${backend.name} change subscriptions', () {
      late EventStore store;

      setUp(() async {
        final session = await backend.open();
        addTearDown(session.close);
        store = session.store;
      });

      test('repeated deletion advances the original blob tombstone', () async {
        const deleted = BlobDeleted(blobId: 'b');
        await store.saveChanges(
          _changes(blobs: const [BlobCreated(blobId: 'b')]),
        );
        await store.saveChanges(_changes(version: 0, blobs: [deleted]));
        await store.saveChanges(_changes(version: 1, blobs: [deleted]));

        final page = await store.getNextBlobMetadatas(0, 3);
        expect(
          page.data.single,
          isA<BlobDeleted>().having((blob) => blob.blobId, 'blobId', 'b'),
        );
        expect(page.next, 3);
      });

      test('deleting an unknown blob rolls back an earlier creation', () async {
        await expectLater(
          store.saveChanges(
            _changes(
              blobs: const [
                BlobCreated(blobId: 'a'),
                BlobDeleted(blobId: 'unknown'),
              ],
            ),
          ),
          throwsA(isA<EventStoreException>()),
        );
        expect((await store.getNextBlobMetadatas(0, 1)).data, isEmpty);
      });

      test('creating a duplicate blob rolls back the first creation', () async {
        const blob = BlobCreated(blobId: 'a');
        await expectLater(
          store.saveChanges(_changes(blobs: [blob, blob])),
          throwsA(isA<EventStoreException>()),
        );
        expect((await store.getNextBlobMetadatas(0, 1)).data, isEmpty);
      });

      test(
        'local write emits one change for repeated writes to a stream',
        () async {
          final command = store.commandChanges.first;
          final streams = <String>[];
          addTearDown(
            store.streamChanges
                .listen((change) => streams.add(change.stream))
                .cancel,
          );

          await store.saveChanges(_changes(count: 4));
          await Future<void>.delayed(Duration.zero);

          final change = await command;
          expect(change.origin, ChangeOrigin.local);
          expect(change.commandId, CommandId('actor', 1));
          expect(
            (await store.getState()).logVersion,
            CommandDependency({'actor': 1}),
          );
          expect(streams, ['test']);
        },
      );

      test(
        'remote write emits one change per affected stream in order',
        () async {
          final command = store.commandChanges.first;
          final streams = <String>[];
          addTearDown(
            store.streamChanges
                .listen((change) => streams.add(change.stream))
                .cancel,
          );
          final stored = _storedCommand(CommandId('remote', 1), [
            'test',
            'other',
            'test',
          ]);

          await store.addStoredCommand(stored);
          await Future<void>.delayed(Duration.zero);

          final change = await command;
          expect(change.origin, ChangeOrigin.remote);
          expect(change.commandId, stored.commandId);
          expect(streams, ['test', 'other']);
        },
      );

      test('empty and rejected local writes emit no changes', () async {
        final commands = <CommandChange>[];
        final events = <StreamChange>[];
        final commandSubscription = store.commandChanges.listen(commands.add);
        final eventSubscription = store.streamChanges.listen(events.add);
        addTearDown(commandSubscription.cancel);
        addTearDown(eventSubscription.cancel);

        await store.saveChanges(_changes(count: 0));
        await expectLater(
          store.saveChanges(_changes(dependency: CommandDependency({'x': 1}))),
          throwsStateError,
        );
        await store.saveChanges(_changes());
        await Future<void>.delayed(Duration.zero);

        expect(commands, hasLength(1));
        expect(commands.single.commandId, CommandId('actor', 1));
        expect(events.map((event) => event.stream), ['test']);
      });

      test('rolled back write emits no changes', () async {
        final commands = <CommandChange>[];
        final events = <StreamChange>[];
        final commandSubscription = store.commandChanges.listen(commands.add);
        final eventSubscription = store.streamChanges.listen(events.add);
        addTearDown(commandSubscription.cancel);
        addTearDown(eventSubscription.cancel);
        final valid = _changes();

        await expectLater(
          store.saveChanges(
            CommandChanges(
              blobs: const [],
              actor: valid.actor,
              dependency: valid.dependency,
              occuredAt: valid.occuredAt,
              locks: valid.locks,
              events: [valid.events.single, _FailingAppend()],
            ),
          ),
          throwsA(isA<EventStoreException>()),
        );
        await store.saveChanges(valid);
        await Future<void>.delayed(Duration.zero);

        expect(commands, hasLength(1));
        expect(commands.single.commandId, CommandId('actor', 1));
        expect(events, hasLength(1));
      });

      test('rejected remote write emits no changes', () async {
        final commands = <CommandChange>[];
        final events = <StreamChange>[];
        final commandSubscription = store.commandChanges.listen(commands.add);
        final eventSubscription = store.streamChanges.listen(events.add);
        addTearDown(commandSubscription.cancel);
        addTearDown(eventSubscription.cancel);

        await expectLater(
          store.addStoredCommand(
            _storedCommand(CommandId('remote', 2), ['test']),
          ),
          throwsA(isA<OutOfOrderException>()),
        );
        await store.addStoredCommand(
          _storedCommand(CommandId('remote', 1), ['test']),
        );
        await Future<void>.delayed(Duration.zero);

        expect(commands, hasLength(1));
        expect(events, hasLength(1));
      });

      test('a duplicate remote command emits no changes', () async {
        final command = _storedCommand(
          CommandId('remote', 1),
          ['test'],
          blobs: const [BlobCreated(blobId: 'b')],
        );
        await store.addStoredCommand(command);

        final commands = <CommandChange>[];
        final events = <StreamChange>[];
        final blobs = <BlobChange>[];
        addTearDown(store.commandChanges.listen(commands.add).cancel);
        addTearDown(store.streamChanges.listen(events.add).cancel);
        addTearDown(store.blobChanges.listen(blobs.add).cancel);

        await store.addStoredCommand(command);
        await Future<void>.delayed(Duration.zero);

        expect(commands, isEmpty);
        expect(events, isEmpty);
        expect(blobs, isEmpty);
      });

      test('both channels broadcast to concurrent listeners', () async {
        final firstCommand = store.commandChanges.first;
        final secondCommand = store.commandChanges.first;
        final firstEvent = store.streamChanges.first;
        final secondEvent = store.streamChanges.first;

        await store.saveChanges(_changes());

        expect((await firstCommand).commandId, CommandId('actor', 1));
        expect((await secondCommand).commandId, CommandId('actor', 1));
        expect((await firstEvent).stream, 'test');
        expect((await secondEvent).stream, 'test');
      });

      test('new listeners receive only future writes', () async {
        await store.saveChanges(_changes());
        final command = store.commandChanges.first;
        final event = store.streamChanges.first;

        await store.saveChanges(_changes(version: 0));

        expect((await command).commandId, CommandId('actor', 2));
        expect((await event).stream, 'test');
      });
    });
  }
}

CommandChanges _changes({
  List<BlobMetadata> blobs = const [],
  int count = 1,
  int version = -1,
  CommandDependency? dependency,
}) {
  final time = DateTime.utc(2026);
  return CommandChanges(
    blobs: blobs,
    actor: 'actor',
    dependency: dependency ?? CommandDependency(),
    occuredAt: time,
    locks: [StreamLock(streamPath: 'test', originatingStreamVersion: version)],
    events: [
      for (var index = 0; index < count; index++)
        EventAppend(
          streamPath: 'test',
          encodedEvent: EncodedEvent(kind: 'test', bytes: Uint8List(0)),
          occuredAt: time,
        ),
    ],
  );
}

StoredCommand _storedCommand(
  CommandId commandId,
  List<String> streams, {
  List<BlobMetadata> blobs = const [],
}) {
  final time = DateTime.utc(2026);
  return StoredCommand(
    blobs: blobs,
    commandId: commandId,
    dependency: CommandDependency(),
    occuredAt: time,
    events: [
      for (final stream in streams)
        StoredCommandEvent(
          streamPath: stream,
          encodedEvent: EncodedEvent(kind: 'test', bytes: Uint8List(0)),
          occuredAt: time,
        ),
    ],
  );
}

final class _FailingAppend extends EventAppend {
  _FailingAppend()
    : super(
        streamPath: 'test',
        encodedEvent: EncodedEvent(kind: 'test', bytes: Uint8List(0)),
        occuredAt: DateTime.utc(2026),
      );

  @override
  EncodedEvent get encodedEvent =>
      throw const FormatException('injected failure');
}
