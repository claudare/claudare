import 'dart:async';
import 'dart:convert';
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
import 'package:transport/transport.dart';
import 'package:transport_test/transport_test.dart';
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
        final configurations = <(String, String, String)>[];
        final bootstrap = _bootstrap(
          TestTransport(),
          createTransport: ({required url, required actor, required group}) {
            configurations.add((url, actor, group));
            final transport = TestTransport();
            transports.add(transport);
            return transport;
          },
        );
        final system = await _system(bootstrap, enabled: initiallyEnabled);
        final app = await bootstrap.initialize(system: system);
        await app.command.createNote('retained-note');
        final coordinator = bootstrap.syncCoordinator!;
        final connected = coordinator.changes.firstWhere(
          (sync) => sync.connection == SyncConnectionState.connected,
        );
        final config = ProxyTransportConfig(
          url: 'wss://replacement.test',
          group: 'replacement',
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
        expect(bootstrap.syncCoordinator, same(coordinator));
        expect(configurations.last, (
          'wss://replacement.test',
          system.identity.publicKey.toString(),
          'replacement',
        ));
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
      createTransport: ({required url, required actor, required group}) {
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
        bootstrap.syncCoordinator!.snapshot.connection,
        SyncConnectionState.connecting,
      );
      await application.command.createNote('offline-note');
      expect(await readNoteList(application), hasLength(1));
      connecting.complete();
    },
  );

  test('repeated initialization starts only one coordinator', () async {
    final transport = TestTransport();
    final bootstrap = _bootstrap(transport);
    final system = await _system(bootstrap);
    final application = await bootstrap.initialize(system: system);
    final coordinator = bootstrap.syncCoordinator;
    expect(await bootstrap.initialize(system: system), same(application));
    expect(bootstrap.syncCoordinator, same(coordinator));
    expect(transport.starts, 1);
  });

  for (final enabled in <bool?>[null, false]) {
    test('sync choice $enabled opens no transport', () async {
      final transport = TestTransport();
      final bootstrap = _bootstrap(transport);
      final system = await _system(bootstrap, enabled: enabled);
      await bootstrap.initialize(system: system);
      expect(transport.starts, 0);
      expect(
        bootstrap.syncCoordinator!.snapshot.connection,
        SyncConnectionState.idle,
      );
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
        bootstrap.syncCoordinator!.snapshot.connection,
        SyncConnectionState.reconnecting,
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
    expect(
      second.syncCoordinator!.snapshot.connection,
      SyncConnectionState.idle,
    );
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
    final coordinator = bootstrap.syncCoordinator!;
    final stopped = coordinator.changes.firstWhere(
      (sync) => sync.connection == SyncConnectionState.idle,
    );
    await system.peering.mergeReplicationData(remote.getReplicationData());
    await stopped;
    expect(transport.closed, isTrue);
    expect(bootstrap.syncCoordinator, same(coordinator));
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
          createTransport: ({required url, required actor, required group}) {
            groups.add(group);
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
        await remote.mergeReplicationData(system.peering.getReplicationData());
        await system.peering.mergeReplicationData(remote.getReplicationData());
        await system.peering.mergeReplicationData(
          observer.getReplicationData(),
        );
        await remote.updateProxyConfig(config);
        await bootstrap.initialize(system: system);
        final pair = createMemoryPeerPair(
          firstActor: system.identity.publicKey.toString(),
          secondActor: remote.ownPublicKey.toString(),
        );
        final mux = PeerMultiplexer(pair.second.channel);
        addTearDown(mux.close);
        final channel = mux.channel('peering');
        final initial = Completer<void>();
        final messages = channel.stream.listen((_) {
          if (!initial.isCompleted) initial.complete();
        });
        addTearDown(messages.cancel);
        final observerPair = createMemoryPeerPair(
          firstActor: system.identity.publicKey.toString(),
          secondActor: observer.ownPublicKey.toString(),
        );
        final observerMux = PeerMultiplexer(observerPair.second.channel);
        addTearDown(observerMux.close);
        final observerMessages = StreamIterator(
          observerMux.channel('peering').stream,
        );
        addTearDown(observerMessages.cancel);
        transports.first.discovery.add(pair.first);
        transports.first.discovery.add(observerPair.first);
        await initial.future;
        expect(await observerMessages.moveNext(), isTrue);
        const codec = PeeringReplicationMessageCodec();
        final initialState = codec.decode(
          observerMessages.current,
        ) as PeeringReplicationMessageState;
        await observer.mergeReplicationData(initialState.state);
        expect(observer.proxyConfig?.group, 'notes');
        final forwarded = observerMessages.moveNext();
        final coordinator = bootstrap.syncCoordinator!;
        final applied = coordinator.changes.firstWhere(
          (sync) =>
              sync.connection ==
              (config == null
                  ? SyncConnectionState.idle
                  : SyncConnectionState.connected),
        );
        channel.sink.add(
          codec.encode(
            PeeringReplicationMessageState(remote.getReplicationData()),
          ),
        );
        await applied;
        expect(bootstrap.syncCoordinator, same(coordinator));
        expect(await forwarded, isTrue);
        final update = codec.decode(
          observerMessages.current,
        ) as PeeringReplicationMessageState;
        await observer.mergeReplicationData(update.state);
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
    final coordinator = bootstrap.syncCoordinator!;
    final stopped = coordinator.changes.firstWhere(
      (sync) => sync.connection == SyncConnectionState.idle,
    );
    await system.peering.updateProxyConfig(null);
    await stopped;
    expect(bootstrap.syncCoordinator, same(coordinator));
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
    expect(
      bootstrap.syncCoordinator!.snapshot.connection,
      SyncConnectionState.closed,
    );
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
      final pair = createMemoryPeerPair(
        firstActor: firstSystem.identity.publicKey.toString(),
        secondActor: secondSystem.identity.publicKey.toString(),
      );
      firstTransport.discovery.add(pair.first);
      secondTransport.discovery.add(pair.second);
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
      expect(first.syncCoordinator!.snapshot.activePeers, [
        secondSystem.identity.publicKey.toString(),
      ]);
      expect(second.syncCoordinator!.snapshot.activePeers, [
        firstSystem.identity.publicKey.toString(),
      ]);
    },
  );

  test('reset stops replication with a SQLite write response still pending', () async {
    final support = TempSupportDirectory();
    addTearDown(support.delete);
    final filepath = await support.getFilePath('main.sqlite');
    final transport = TestTransport();
    final sqlite = _ObservedSqlite();
    final bootstrap = _bootstrap(transport, sqlite: sqlite);
    final system = await _system(bootstrap, filepath: filepath);
    await system.peering.mergeReplicationData(
      (await Peering.create(
        MemoryPeeringStore(),
        PublicKey.staticValue(2),
      )).getReplicationData(),
    );
    await bootstrap.initialize(system: system);
    final pair = createMemoryPeerPair(
      firstActor: _actor(1),
      secondActor: _actor(2),
    );
    final codec = const CommandReplicationMessageCodec();
    final commands = PeerMultiplexer(pair.second.channel).channel('commands');
    final subscribed = Completer<void>();
    final messages = <CommandReplicationMessage>[];
    final subscription = commands.stream.listen((message) {
      final decoded = codec.decode(utf8.encode(message));
      messages.add(decoded);
      if (decoded is CommandReplicationMessageDependency) subscribed.complete();
    });
    addTearDown(subscription.cancel);
    transport.discovery.add(pair.first);
    await subscribed.future.timeout(const Duration(seconds: 5));
    // Use a real Notes command so the received write follows the normal codec.
    final sourceBootstrap = _bootstrap(TestTransport());
    final sourceSystem = await _system(sourceBootstrap, enabled: false);
    final sourceApp = await sourceBootstrap.initialize(system: sourceSystem);
    await sourceApp.command.createNote('incoming-note');
    final command = await sourceSystem.eventStore.getStoredCommand(
      CommandId(sourceSystem.identity.publicKey.toString(), 1),
    );
    sqlite.holdNextTransaction = true;
    commands.sink.add(
      utf8.decode(codec.encode(CommandReplicationMessageCommand(command!))),
    );
    await sqlite.transactionHeld.future.timeout(const Duration(seconds: 5));
    await bootstrap.close();
    await support.delete();
    expect(transport.closed, isTrue);
    expect(File(filepath).existsSync(), isFalse);
    final published = system.eventStore.commandChanges.first;
    sqlite.releaseTransaction.complete();
    await published.timeout(const Duration(seconds: 5));
    expect(messages.whereType<CommandReplicationMessageCommandAck>(), isEmpty);
    expect(bootstrap.syncCoordinator!.snapshot.activePeers, isEmpty);
  });
}

String _actor(int value) => PublicKey.staticValue(value).toString();

NoteBootstrap _bootstrap(
  TestTransport transport, {
  IsolateSqlite? sqlite,
  NoteTransportFactory? createTransport,
}) {
  final bootstrap = NoteBootstrap(
    logger: const NoopLogger(),
    timeProvider: FakeTimeProviderStatic.zero(),
    sqlite: sqlite,
    createTransport:
        createTransport ??
        ({required url, required actor, required group}) => transport,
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
  set holdNextTransaction(bool value) =>
      _observation.holdNextTransaction = value;
  Completer<void> get transactionHeld => _observation.transactionHeld;
  Completer<void> get releaseTransaction => _observation.releaseTransaction;

  @override
  Future<T> transaction<T>(T Function(SyncContext) action) async {
    final hold = _observation.holdNextTransaction;
    holdNextTransaction = false;
    final result = await super.transaction(action);
    if (hold) {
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
  bool holdNextTransaction = false;
  final transactionHeld = Completer<void>();
  final releaseTransaction = Completer<void>();
}
