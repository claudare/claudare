import 'package:id_generator/id_generator.dart';

import 'dart:typed_data';

import 'package:cqrs/cqrs.dart';

import 'package:cqrs/src/cqrs/command/command_changes.dart';
import 'package:cqrs/src/cqrs/command/command_executor.dart';
import 'package:test/test.dart';
import 'package:time_provider/time_provider.dart';

void main() {
  CqrsRuntime runtime([BlobStore? blobs]) => CqrsRuntime(
    eventStore: MemoryEventStore(),
    blobStore: blobs,
    actor: 'actor',
    idGenerator: IdGeneratorSequential(),
    timeProvider: FakeTimeProviderStatic.unixMilliseconds(0),
  )..eventRegistry.add(const _EventCodec());

  test('runtime shares committed blob bytes with command handlers', () async {
    final app = runtime(MemoryBlobStore());
    late String id;
    await app.execute(
      _CallbackCommand((ctx) async {
        final stream = ctx.stream<_Event>('new');
        await stream.mustNotExist();
        id = await ctx.blob.save(Uint8List.fromList([7]));
        stream.append(const _Event());
      }),
    );
    expect(await app.readBlob(id), [7]);
    await app.execute(
      _CallbackCommand((ctx) async {
        final stream = ctx.stream<_Event>('another');
        await stream.mustNotExist();
        expect(await ctx.blob.read(id), [7]);
        ctx.blob.delete(id);
        stream.append(const _Event());
      }),
    );
    expect(await app.readBlob(id), isNull);
  });

  test('runtime reports disabled blob access', () async {
    final app = runtime();
    expect(() => app.readBlob('a'), throwsA(isA<BlobNotEnabledException>()));
    await expectLater(
      app.execute(
        _CallbackCommand((ctx) async {
          await ctx.blob.read('a');
        }),
      ),
      throwsA(isA<BlobNotEnabledException>()),
    );
  });

  test(
    'blob-only command failure cleans up saves and preserves pending deletions',
    () async {
      final bytes = MemoryBlobStore();
      await bytes.save('existing', Uint8List(1));
      await expectLater(
        runtime(bytes).execute(
          _CallbackCommand((ctx) async {
            await ctx.blob.save(Uint8List(2));
            ctx.blob.delete('existing');
          }),
        ),
        throwsException,
      );
      expect(await bytes.listIds(), ['existing']);
    },
  );

  test('handler failure cleans up saved bytes', () async {
    final bytes = MemoryBlobStore();
    final failure = StateError('failed');
    await expectLater(
      runtime(bytes).execute(
        _CallbackCommand((ctx) async {
          await ctx.blob.save(Uint8List(1));
          throw failure;
        }),
      ),
      throwsA(same(failure)),
    );
    expect(await bytes.listIds(), isEmpty);
  });

  test('store rejection cleans up saved bytes', () async {
    final bytes = MemoryBlobStore();
    await expectLater(
      runtime(bytes).execute(
        _CallbackCommand((ctx) async {
          final stream = ctx.stream<_Event>('new');
          await stream.mustNotExist();
          stream.append(const _Event());
          await ctx.blob.save(Uint8List(1));
          ctx.blob.delete('unknown');
        }),
      ),
      throwsException,
    );
    expect(await bytes.listIds(), isEmpty);
  });

  test('propagates command exceptions unchanged', () async {
    final database = MemoryEventStore();
    final exception = FormatException('invalid command');

    await expectLater(
      _executor(database).execute(_ThrowingCommand(exception)),
      throwsA(same(exception)),
    );

    expect((await database.getState()).lastCommandLogPosition, -1);
  });

  test('propagates command errors unchanged', () async {
    final database = MemoryEventStore();
    final error = StateError('broken invariant');

    await expectLater(
      _executor(database).execute(_ThrowingCommand(error)),
      throwsA(same(error)),
    );

    expect((await database.getState()).lastCommandLogPosition, -1);
  });

  for (final acquireStream in [false, true]) {
    test('skips saving an empty command with locks: $acquireStream', () async {
      final database = MemoryEventStore();
      final store = _RecordingEventStore();

      await _executor(database, eventStore: store).execute(
        _CallbackCommand((context) async {
          if (acquireStream) {
            await context.stream<_Event>('new').mustNotExist();
          }
        }),
      );

      expect(store.savedChanges, isEmpty);
    });
  }

  test('seals the context when an empty command completes', () async {
    final database = MemoryEventStore();
    late CommandContextApi context;

    await _executor(database)
        .execute(_CallbackCommand((value) async => context = value));

    expect(() => context.stream<_Event>('new'), throwsStateError);
  });

  test('persists events in append order across streams', () async {
    final database = MemoryEventStore();

    await _executor(database).execute(
      _CallbackCommand((context) async {
        final first = context.stream<_Event>('first');
        final second = context.stream<_Event>('second');
        await first.mustNotExist();
        await second.mustNotExist();

        first.append(const _Event());
        second.append(const _Event());
        // a bit awkward, but okay
        context.stream<_Event>('first').append(const _Event());
      }),
    );

    final events = await database.getLogEvents(const LogFilter.all(), 0);
    expect(events.data.map((event) => event.streamPath), [
      'first',
      'second',
      'first',
    ]);
  });
}

CommandExecutor _executor(MemoryEventStore database, {EventStore? eventStore}) {
  final registry = EventRegistry()..add(const _EventCodec());
  return CommandExecutor(
    idGenerator: IdGeneratorSequential(),
    actor: 'test-actor',
    eventStore: eventStore ?? database,
    streamReader: LogPlayer(eventStore ?? database).streamReader,
    timeProvider: FakeTimeProviderStatic.unixMilliseconds(0),
    eventRegistry: registry,
  );
}

class _ThrowingCommand implements Command {
  final Object failure;

  const _ThrowingCommand(this.failure);

  @override
  Future<void> handle(CommandContextApi ctx) async {
    final stream = ctx.stream<_Event>('new');
    await stream.mustNotExist();
    stream.append(const _Event());
    throw failure;
  }
}

final class _CallbackCommand implements Command {
  final Future<void> Function(CommandContextApi) _handle;

  const _CallbackCommand(this._handle);

  @override
  Future<void> handle(CommandContextApi ctx) => _handle(ctx);
}

final class _RecordingEventStore extends MemoryEventStore {
  final List<CommandChanges> savedChanges = [];

  @override
  Future<void> saveChanges(CommandChanges changes) {
    savedChanges.add(changes);
    return super.saveChanges(changes);
  }
}

final class _Event {
  const _Event();
}

final class _EventCodec implements EventCodec<_Event> {
  const _EventCodec();

  @override
  String get kind => 'event';

  @override
  _Event fromBytes(Uint8List bytes) => const _Event();

  @override
  Uint8List toBytes(_Event event) => Uint8List(0);
}
