import 'dart:io';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:notes/application/note_bootstrap.dart';
import 'package:peering/peering.dart';
import 'package:support_directory/support_directory.dart';
import 'package:time_provider/time_provider.dart';

import '../support/queries.dart';

NoteBootstrap _bootstrap({IsolateSqlite? sqlite}) => NoteBootstrap(
  logger: const NoopLogger(),
  timeProvider: FakeTimeProviderStatic.zero(),
  sqlite: sqlite,
);

void main() {
  for (final actor in [false, true]) {
    for (final server in [false, true]) {
      test('database reopens with actor=$actor and server=$server', () async {
        final support = TempSupportDirectory();
        addTearDown(support.delete);
        final filepath = await support.getFilePath('main.sqlite');
        final first = _bootstrap();
        addTearDown(first.close);
        final system = await first.initializeSystem(dbFilepath: filepath);
        expect(
          await first.initializeSystem(dbFilepath: filepath),
          same(system),
        );
        if (actor) await system.peering.selfRegister('Laptop');
        if (actor && server) {
          await system.peering.updateProxyTransport(
            ProxyTransportConfig(url: 'wss://example.test', group: 'notes'),
          );
        }
        await first.close();

        final second = _bootstrap();
        addTearDown(second.close);
        final reopened = await second.initializeSystem(dbFilepath: filepath);
        expect(reopened.identity.publicKey, system.identity.publicKey);
        expect(reopened.peering.needsSetup, !actor);
        if (actor) {
          expect(
            (await reopened.peering.transport).proxyConfig().isDefined,
            server,
          );
        }
      });
    }
  }

  test('shutdown closes the shared database once', () async {
    final sqlite = _CountingSqlite();
    final bootstrap = _bootstrap(sqlite: sqlite);
    final system = await bootstrap.initializeSystem(
      dbFilepath: IsolateSqlite.memoryFilename,
    );
    await system.peering.selfRegister('Laptop');
    await bootstrap.initialize(system: system);
    await bootstrap.close();
    await bootstrap.close();
    expect(sqlite.closeCount, 1);
  });

  test('shutdown during setup closes the shared database', () async {
    final sqlite = _CountingSqlite();
    final bootstrap = _bootstrap(sqlite: sqlite);
    await bootstrap.initializeSystem(dbFilepath: IsolateSqlite.memoryFilename);
    await bootstrap.close();
    expect(sqlite.closeCount, 1);
  });

  test('configuration migration failure closes the database once', () async {
    final support = TempSupportDirectory();
    addTearDown(support.delete);
    final filepath = await support.getFilePath('main.sqlite');
    final seed = IsolateSqlite();
    await seed.open(filepath);
    await seed.execute('CREATE TABLE migrations_ess (wrong INT)');
    await seed.close();
    final sqlite = _CountingSqlite();
    final bootstrap = _bootstrap(sqlite: sqlite);
    addTearDown(bootstrap.close);
    await expectLater(
      bootstrap.initializeSystem(dbFilepath: filepath),
      throwsA(isA<Exception>()),
    );
    await bootstrap.close();
    expect(sqlite.closeCount, 1);
  });

  test('new commands use the configured actor', () async {
    final bootstrap = _bootstrap();
    addTearDown(bootstrap.close);
    final system = await bootstrap.initializeSystem(
      dbFilepath: IsolateSqlite.memoryFilename,
    );
    await system.peering.selfRegister('Laptop');
    final application = await bootstrap.initialize(system: system);
    await application.command.createNote('note');
    final commands = await system.eventStore.getNextCommandIds(
      CommandDependency(),
      10,
    );
    expect(commands.single.actor, system.identity.publicKey.toString());
  });

  test('reopened Notes commands use the same device key', () async {
    final support = TempSupportDirectory();
    addTearDown(support.delete);
    final filepath = await support.getFilePath('main.sqlite');
    final first = _bootstrap();
    addTearDown(first.close);
    final firstSystem = await first.initializeSystem(dbFilepath: filepath);
    await firstSystem.peering.selfRegister('Laptop');
    final old = await first.initialize(system: firstSystem);
    await old.command.createNote('note');
    await old.command.updateNoteTitle('note', 'Existing note');
    await first.close();

    final second = _bootstrap();
    addTearDown(second.close);
    final system = await second.initializeSystem(dbFilepath: filepath);
    final actor = system.identity.publicKey.toString();
    final application = await second.initialize(system: system);
    expect((await readNote(application, 'note')).title, 'Existing note');
    await application.command.updateNoteTitle('note', 'Updated note');
    final commands = await system.eventStore.getNextCommandIds(
      CommandDependency(),
      10,
    );
    expect(commands.map((id) => id.actor), [actor, actor, actor]);
  });

  test(
    'a closed database copy carries notes, settings, and pairings',
    () async {
      final support = TempSupportDirectory();
      addTearDown(support.delete);
      final filepath = await support.getFilePath('main.sqlite');
      final copiedPath = await support.getFilePath('copied.sqlite');
      final first = _bootstrap();
      addTearDown(first.close);
      final system = await first.initializeSystem(dbFilepath: filepath);
      final identity = system.identity;
      final peer = PublicKey.staticValue(46);
      await system.peering.selfRegister('Laptop');
      await system.peering.acceptPeer(peer);
      await system.peering.updateProxyTransport(
        ProxyTransportConfig(url: 'ws://localhost:7000', group: 'notes'),
      );
      final application = await first.initialize(system: system);
      await application.command.createNote('note');
      await application.command.updateNoteTitle('note', 'Copied note');
      await first.close();
      await File(filepath).copy(copiedPath);

      final second = _bootstrap();
      addTearDown(second.close);
      final copied = await second.initializeSystem(dbFilepath: copiedPath);
      expect(copied.identity.publicKey, identity.publicKey);
      expect((await copied.peering.membership).activePeers().single, peer);
      expect(
        (await copied.peering.transport).proxyConfig().url,
        'ws://localhost:7000',
      );
      final restored = await second.initialize(system: copied);
      expect((await readNote(restored, 'note')).title, 'Copied note');
    },
  );

  test(
    'database reset clears notes, settings, identity, and pairings',
    () async {
      final support = TempSupportDirectory();
      addTearDown(support.delete);
      final filepath = await support.getFilePath('main.sqlite');
      final first = _bootstrap();
      addTearDown(first.close);
      final system = await first.initializeSystem(dbFilepath: filepath);
      final identity = system.identity;
      await system.peering.selfRegister('Laptop');
      await system.peering.acceptPeer(PublicKey.staticValue(46));
      await system.peering.updateProxyTransport(
        ProxyTransportConfig(url: 'ws://localhost:7000', group: 'notes'),
      );
      final application = await first.initialize(system: system);
      await application.command.createNote('note');
      await first.close();
      await support.delete();
      expect(File(filepath).existsSync(), isFalse);

      final second = _bootstrap();
      addTearDown(second.close);
      await support.getDirectory();
      final reopened = await second.initializeSystem(dbFilepath: filepath);
      expect(reopened.identity.publicKey, isNot(identity.publicKey));
      expect(reopened.peering.needsSetup, isTrue);
      expect(
        await reopened.eventStore.getLogPosition(const LogFilter.all()),
        -1,
      );
    },
  );

  test('database reset deletes all SQLite sidecars', () async {
    final support = TempSupportDirectory();
    addTearDown(support.delete);
    final filepath = await support.getFilePath('main.sqlite');
    final bootstrap = _bootstrap();
    addTearDown(bootstrap.close);
    await bootstrap.initializeSystem(dbFilepath: filepath);
    await bootstrap.close();
    for (final suffix in ['-wal', '-shm', '-journal']) {
      await File('$filepath$suffix').writeAsString('');
    }
    await support.delete();
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      expect(File('$filepath$suffix').existsSync(), isFalse);
    }
  });
}

class _CountingSqlite extends IsolateSqlite {
  int closeCount = 0;

  @override
  Future<void> close() async {
    closeCount++;
    await super.close();
  }
}
