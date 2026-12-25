import 'dart:async';
import 'dart:io';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:notes/application/note_bootstrap.dart';
import 'package:notes/application/note_system.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport_proxy/transport_proxy.dart';
import 'package:support_directory/support_directory.dart';

import '../sync_test_transport.dart';

import '../support/queries.dart';

void main() {
  for (final initiallyEnabled in [false, true]) {
    test(
      'applying settings creates a fresh configured transport from enabled=$initiallyEnabled',
      () async {
        final transports = <TestTransport>[];
        final configurations = <ProxyTransportConfig>[];
        final bootstrap = _bootstrap(
          TestTransport(),
          createTransport: (config) {
            configurations.add(config);
            final transport = TestTransport();
            transports.add(transport);
            return transport;
          },
        );
        final system = await _system(bootstrap, enabled: initiallyEnabled);
        final app = await bootstrap.initialize(system: system);
        await app.command.createNote('retained-note');
        final connectivity = bootstrap.connectivity!;
        final config = ProxyTransportConfig(
          url: 'wss://replacement.test',
          group: 'replacement',
        );
        final connected = connectivity.changes.firstWhere(
          (sync) =>
              sync.connection == ConnectionState.connected &&
              configurations.last == config,
        );
        if (initiallyEnabled) {
          await system.peering.updateProxyConfig(config);
        } else {
          final peer = await Peering.create(
            MemoryPeeringStore(),
            PublicKey.staticValue(2),
          );
          await peer.updateProxyConfig(config);
          await system.peering.mergeReplicationData(peer.getReplicationData());
        }
        await connected;
        expect(bootstrap.connectivity, same(connectivity));
        expect(configurations.last, config);
        expect(transports.last.starts, 1);
        expect(transports, hasLength(initiallyEnabled ? 2 : 1));
        if (initiallyEnabled) expect(transports.first.closed, isTrue);
        expect(await readNoteList(app), hasLength(1));
      },
    );
  }

  test('a name change keeps the current transport', () async {
    final transports = <TestTransport>[];
    final bootstrap = _bootstrap(
      TestTransport(),
      createTransport: (_) {
        final transport = TestTransport();
        transports.add(transport);
        return transport;
      },
    );
    final system = await _system(bootstrap);
    await bootstrap.initialize(system: system);
    await system.peering.changeName('Renamed');
    await Future<void>.delayed(Duration.zero);
    expect(transports, hasLength(1));
    expect(transports.single.closed, isFalse);
  });

  test(
    'startup permits local editing without waiting for connectivity',
    () async {
      final transport = TestTransport();
      final connecting = Completer<void>();
      transport.onStart = () => connecting.future;
      final bootstrap = _bootstrap(transport);
      final system = await _system(bootstrap);
      final application = await bootstrap.initialize(system: system);
      expect(transport.starts, 1);
      expect(
        bootstrap.connectivity!.snapshot.connection,
        ConnectionState.connecting,
      );
      await application.command.createNote('offline-note');
      expect(await readNoteList(application), hasLength(1));
      connecting.complete();
    },
  );

  test('repeated initialization keeps the same connectivity', () async {
    final transport = TestTransport();
    final bootstrap = _bootstrap(transport);
    final system = await _system(bootstrap);
    final application = await bootstrap.initialize(system: system);
    final connectivity = bootstrap.connectivity!;
    expect(await bootstrap.initialize(system: system), same(application));
    expect(bootstrap.connectivity, same(connectivity));
    expect(transport.starts, 1);
  });

  for (final enabled in <bool?>[null, false]) {
    test('sync choice $enabled opens no transport', () async {
      final transport = TestTransport();
      final bootstrap = _bootstrap(transport);
      final system = await _system(bootstrap, enabled: enabled);
      await bootstrap.initialize(system: system);
      expect(transport.starts, 0);
      expect(bootstrap.connectivity!.snapshot.connection, ConnectionState.idle);
    });
  }

  test(
    'connection failure leaves Notes usable while reconnect is scheduled',
    () async {
      final transport = TestTransport()
        ..onStart = () async => throw Exception('offline');
      final bootstrap = _bootstrap(transport);
      final system = await _system(bootstrap);
      final application = await bootstrap.initialize(system: system);
      await application.command.createNote('local-note');
      expect(
        bootstrap.connectivity!.snapshot.connection,
        ConnectionState.reconnecting,
      );
      expect(await readNoteList(application), hasLength(1));
    },
  );

  test('local notes remain editable after removal across restarts', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/notes.sqlite';
    final first = _bootstrap(TestTransport());
    final system = await _system(first, filepath: path);
    final app = await first.initialize(system: system);
    await app.command.createNote('local');
    final remote = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(2),
    );
    await remote.removePeer(system.identity.publicKey);
    await system.peering.mergeReplicationData(remote.getReplicationData());
    await first.close();

    final second = _bootstrap(TestTransport());
    final reopened = await second.initializeSystem(dbFilepath: path);
    final local = await second.initialize(system: reopened);
    await local.command.updateNoteTitle('local', 'Edited offline');
    expect((await readNote(local, 'local')).title, 'Edited offline');
    expect(second.connectivity!.snapshot.connection, ConnectionState.idle);
  });

  test('local removal stops the running transport', () async {
    final transport = TestTransport();
    final bootstrap = _bootstrap(transport);
    final system = await _system(bootstrap);
    await bootstrap.initialize(system: system);
    final remote = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(2),
    );
    await remote.removePeer(system.identity.publicKey);
    final connectivity = bootstrap.connectivity!;
    final stopped = connectivity.changes.firstWhere(
      (sync) => sync.connection == ConnectionState.idle,
    );
    await system.peering.mergeReplicationData(remote.getReplicationData());
    await stopped;
    expect(transport.closed, isTrue);
    expect(bootstrap.connectivity, same(connectivity));
  });

  for (final config in [
    ProxyTransportConfig(url: 'wss://replacement.test', group: 'replacement'),
    null,
  ]) {
    test(
      'a replicated proxy snapshot applies ${config?.group ?? 'disablement'}',
      () async {
        final transports = <TestTransport>[];
        final groups = <String>[];
        final bootstrap = _bootstrap(
          TestTransport(),
          createTransport: (settings) {
            groups.add(settings.group);
            final transport = TestTransport();
            transports.add(transport);
            return transport;
          },
        );
        final system = await _system(bootstrap);
        final remote = await Peering.create(
          MemoryPeeringStore(),
          PublicKey.staticValue(2),
        );
        final observer = await Peering.create(
          MemoryPeeringStore(),
          PublicKey.staticValue(3),
        );
        await observer.mergeReplicationData(
          system.peering.getReplicationData(),
        );
        await remote.mergeReplicationData(system.peering.getReplicationData());
        await system.peering.mergeReplicationData(remote.getReplicationData());
        await system.peering.mergeReplicationData(
          observer.getReplicationData(),
        );
        await remote.updateProxyConfig(config);
        await bootstrap.initialize(system: system);
        final initial = observer.changes.firstWhere(
          (_) =>
              observer.getPeerStatus(remote.ownPublicKey) == PeerStatus.active,
        );
        _connectPeer(transports.first, observer);
        await initial.timeout(const Duration(seconds: 5));
        expect(observer.proxyConfig?.group, 'notes');
        final forwarded = observer.changes.firstWhere(
          (_) => observer.proxyConfig == config,
        );
        final connectivity = bootstrap.connectivity!;
        final applied = connectivity.changes.firstWhere(
          (sync) => config == null
              ? sync.connection == ConnectionState.idle
              : transports.length == 2 &&
                    sync.connection == ConnectionState.connected,
        );
        _connectPeer(transports.first, remote);
        await applied.timeout(const Duration(seconds: 5));
        expect(bootstrap.connectivity, same(connectivity));
        expect(
          await forwarded.timeout(const Duration(seconds: 5)),
          system.identity.publicKey,
        );
        expect(observer.proxyConfig?.group, config?.group);
        expect(transports.first.closed, isTrue);
        if (config == null) {
          expect(transports, hasLength(1));
        } else {
          expect(transports, hasLength(2));
          expect(groups.last, config.group);
        }
      },
    );
  }

  test('disabling proxy settings stops the running transport', () async {
    final transport = TestTransport();
    final bootstrap = _bootstrap(transport);
    final system = await _system(bootstrap);
    await bootstrap.initialize(system: system);
    final connectivity = bootstrap.connectivity!;
    final stopped = connectivity.changes.firstWhere(
      (sync) => sync.connection == ConnectionState.idle,
    );
    await system.peering.updateProxyConfig(null);
    await stopped;
    expect(bootstrap.connectivity, same(connectivity));
    expect(transport.closed, isTrue);
    expect(transport.starts, 1);
  });

  test('shutdown stops transport before SQLite and is idempotent', () async {
    final order = <String>[];
    final transport = TestTransport()..onClose = () => order.add('transport');
    final sqlite = _ObservedSqlite()..onClose = () => order.add('database');
    final bootstrap = _bootstrap(transport, sqlite: sqlite);
    final system = await _system(bootstrap);
    await bootstrap.initialize(system: system);
    await bootstrap.close();
    await bootstrap.close();
    expect(order, ['transport', 'database']);
    expect(bootstrap.connectivity!.snapshot.connection, ConnectionState.closed);
  });

  test(
    'two bootstrapped Notes instances exchange commands in memory',
    () async {
      final firstTransport = TestTransport();
      final secondTransport = TestTransport();
      final first = _bootstrap(firstTransport);
      final second = _bootstrap(secondTransport);
      final firstSystem = await _system(first);
      final secondSystem = await _system(second);
      await _pairIdentities(firstSystem, secondSystem);
      final firstApp = await first.initialize(system: firstSystem);
      final secondApp = await second.initialize(system: secondSystem);
      await firstApp.command.createNote('shared-note');
      final catchup = secondSystem.eventStore.commandChanges.first;
      firstTransport.connect(secondTransport);
      await catchup.timeout(const Duration(seconds: 5));
      expect(await readNoteList(secondApp), hasLength(1));

      final live = firstSystem.eventStore.commandChanges.firstWhere(
        (change) => change.origin == ChangeOrigin.remote,
      );
      await secondApp.command.updateNoteTitle(
        'shared-note',
        'From the other device',
      );
      await live.timeout(const Duration(seconds: 5));
      expect(
        (await readNote(firstApp, 'shared-note')).title,
        'From the other device',
      );
      expect(first.connectivity!.snapshot.activePeers, [
        secondSystem.identity.publicKey,
      ]);
      expect(second.connectivity!.snapshot.activePeers, [
        firstSystem.identity.publicKey,
      ]);
    },
  );

  test(
    'reset stops replication with a SQLite write response still pending',
    () async {
      final support = TempSupportDirectory();
      addTearDown(support.delete);
      final filepath = await support.getFilePath('main.sqlite');
      final transport = TestTransport();
      final sqlite = _ObservedSqlite();
      final bootstrap = _bootstrap(transport, sqlite: sqlite);
      final system = await _system(bootstrap, filepath: filepath);
      final sourceTransport = TestTransport();
      final sourceBootstrap = _bootstrap(sourceTransport);
      final sourceSystem = await _system(sourceBootstrap);
      await _pairIdentities(system, sourceSystem);
      await bootstrap.initialize(system: system);
      final sourceApp = await sourceBootstrap.initialize(system: sourceSystem);
      await sourceApp.command.createNote('incoming-note');
      sqlite.holdCommandWrite = true;
      transport.connect(sourceTransport);
      await sqlite.transactionHeld.future.timeout(const Duration(seconds: 5));
      final disconnected = sourceBootstrap.connectivity!.changes.firstWhere(
        (snapshot) => snapshot.activePeers.isEmpty,
      );
      await bootstrap.close();
      await disconnected.timeout(const Duration(seconds: 5));
      await support.delete();
      expect(transport.closed, isTrue);
      expect(File(filepath).existsSync(), isFalse);
      final published = system.eventStore.commandChanges.first;
      sqlite.releaseTransaction.complete();
      final change = await published.timeout(const Duration(seconds: 5));
      expect(change.origin, ChangeOrigin.remote);
      expect(bootstrap.connectivity!.snapshot.activePeers, isEmpty);
    },
  );
}

void _connectPeer(TestTransport local, Peering peering) {
  const logger = NoopLogger();
  final transport = TestTransport();
  final connectivity = Connectivity(
    peering: peering,
    createTransport: () => transport,
    timeProvider: FakeTimeProviderStatic.zero(),
    logger: logger,
  );
  final coordinator = SyncCoordinator(
    connectivity: connectivity,
    eventStore: MemoryEventStore(),
    logger: logger,
  );
  addTearDown(connectivity.close);
  addTearDown(coordinator.close);
  coordinator.start();
  connectivity.start();
  local.connect(transport);
}

NoteBootstrap _bootstrap(
  TestTransport transport, {
  IsolateSqlite? sqlite,
  NoteTransportFactory? createTransport,
}) {
  final bootstrap = NoteBootstrap(
    logger: const NoopLogger(),
    timeProvider: FakeTimeProviderStatic.zero(),
    sqlite: sqlite,
    createTransport: createTransport ?? (_) => transport,
  );
  addTearDown(bootstrap.close);
  return bootstrap;
}

Future<NoteSystem> _system(
  NoteBootstrap bootstrap, {
  bool? enabled = true,
  String? url = 'ws://example.test',
  String? group = 'notes',
  String filepath = IsolateSqlite.memoryFilename,
}) async {
  final system = await bootstrap.initializeSystem(dbFilepath: filepath);
  await system.peering.changeName('Device');
  if (enabled == true) {
    await system.peering.updateProxyConfig(
      ProxyTransportConfig(url: url ?? '', group: group ?? ''),
    );
  }
  return system;
}

Future<void> _pairIdentities(NoteSystem first, NoteSystem second) async {
  await first.peering.mergeReplicationData(second.peering.getReplicationData());
  await second.peering.mergeReplicationData(first.peering.getReplicationData());
}

class _ObservedSqlite extends IsolateSqlite {
  // Migrations capture the database in isolate messages. Keep test-only
  // completers and callbacks outside that object graph.
  static final _observations = Expando<_SqliteObservation>();

  _ObservedSqlite() {
    _observations[this] = _SqliteObservation();
  }

  _SqliteObservation get _observation => _observations[this]!;
  set onClose(void Function() callback) => _observation.onClose = callback;
  set holdCommandWrite(bool value) => _observation.holdCommandWrite = value;
  Completer<void> get transactionHeld => _observation.transactionHeld;
  Completer<void> get releaseTransaction => _observation.releaseTransaction;

  @override
  Future<T> transaction<T>(T Function(SyncContext) action) async {
    final result = await super.transaction(action);
    // The remote command insert returns true after committing a new command.
    if (_observation.holdCommandWrite && result == true) {
      holdCommandWrite = false;
      transactionHeld.complete();
      await releaseTransaction.future;
    }
    return result;
  }

  @override
  Future<void> close() async {
    _observation.onClose?.call();
    await super.close();
  }
}

class _SqliteObservation {
  void Function()? onClose;
  bool holdCommandWrite = false;
  final transactionHeld = Completer<void>();
  final releaseTransaction = Completer<void>();
}
