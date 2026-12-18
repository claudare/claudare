import 'package:id_generator/id_generator.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:fts/fts.dart';
import 'package:notes_app/notes_app.dart';
import 'package:time_provider/time_provider.dart';

/// Adds a remote title command using only the Notes public API.
Future<void> addRemoteTitleUpdate(
  MemoryEventStore store,
  String noteId,
  String title,
) async {
  final remoteStore = MemoryEventStore();
  final lastPosition = (await store.getState()).lastCommandLogPosition;
  final ids = await store.getNextCommandIds(
    CommandDependency(),
    lastPosition + 1,
  );
  for (final id in ids) {
    final command = await store.getStoredCommand(id);
    await remoteStore.addStoredCommand(command!);
  }

  final remote = NotesApp(
    cqrsRuntime: CqrsRuntime(
      idGenerator: IdGeneratorSequential(),
      eventStore: remoteStore,
      actor: 'remote',
      timeProvider: FakeTimeProviderStatic(DateTime.utc(2026)),
    ),
    fts: NoopFts(),
    logger: const NoopLogger(),
  );
  await remote.command.updateNoteTitle(noteId, title);
  final command = await remoteStore.getStoredCommand(
    const CommandId('remote', 1),
  );
  await store.addStoredCommand(command!);
}
