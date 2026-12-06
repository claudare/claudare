import 'package:id_generator/id_generator.dart';

import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/application/app_version.dart';
import 'package:notes/application/note_bootstrap.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/application/note_bootstrap_provider.dart';
import 'package:fts/fts.dart';
import 'package:notes_app/notes_app.dart';
import 'package:notes/application/notes_app_provider.dart';
import 'package:notes/application/note_system.dart';
import 'package:notes/application/note_system_provider.dart';
import 'package:notes/screens/settings/settings_screen.dart';
import 'package:notes/screens/settings/system_settings_screen.dart';
import 'package:notes/screens/settings/transports_screen.dart';
import 'package:sync/sync.dart';
import 'package:time_provider/time_provider.dart';

import 'package:peering/peering.dart';

import 'setup/setup_test_helpers.dart';

void main() {
  testWidgets('System settings displays the app version last', (tester) async {
    final system = await testSystem(syncEnabled: false);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('App version'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    expect(_value(tester, 'App version'), appVersionLabel());
    final lastTile = tester.widgetList<ListTile>(find.byType(ListTile)).last;
    expect((lastTile.title as Text).data, 'App version');
    expect(lastTile.subtitle, isA<SelectableText>());
  });

  testWidgets('support directory is selectable and appears above reset', (
    tester,
  ) async {
    final system = await testSystem(syncEnabled: false);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Reset database'),
      160,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(_value(tester, 'Support directory'), 'unused');
    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    final directoryIndex = tiles.indexWhere(
      (tile) => (tile.title as Text).data == 'Support directory',
    );
    expect(tiles[directoryIndex].subtitle, isA<SelectableText>());
    expect((tiles[directoryIndex + 1].title as Text).data, 'Reset database');
  });

  testWidgets('Settings contains notes, Devices and System submenus', (
    tester,
  ) async {
    final system = await testSystem(syncEnabled: false);
    final application = _application(system);
    await application.command.createNote(application.generateNoteId());
    await tester.pumpWidget(
      _screen(system, application, systemSettings: false),
    );
    await tester.pumpAndSettle();

    expect(_value(tester, 'Active Note Count'), '1');
    expect(find.byType(ListTile), findsNWidgets(4));
    expect(find.text('Devices'), findsOneWidget);
    expect(find.byIcon(Icons.build), findsOneWidget);
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(find.text('Pair another device'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    for (final label in [
      'Transport',
      'Event Count',
      'Command Count',
      'Reset database',
      'App version',
      'Support directory',
    ]) {
      expect(find.text(label), findsNothing);
    }
    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    expect(find.text('Active Note Count'), findsNothing);
    expect(find.text('System'), findsOneWidget);
    for (final label in ['Event Count', 'Command Count']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Transport'), findsNothing);
    expect(find.text('Replication'), findsNothing);
    expect(find.text('Device public key'), findsNothing);
    expect(find.text('Peers'), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(_value(tester, 'Active Note Count'), '1');
  });

  testWidgets('Transports displays saved proxy and refreshes after saving', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final system = _system(peering);
    await tester.pumpWidget(
      _screen(system, _application(system), systemSettings: false),
    );
    await tester.pumpAndSettle();
    final tiles = tester.widgetList<ListTile>(find.byType(ListTile)).toList();
    expect((tiles[1].title as Text).data, 'Devices');
    expect((tiles[2].title as Text).data, 'Transports');
    expect((tiles[3].title as Text).data, 'System');
    await tester.tap(find.text('Transports'));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Proxy'), 'Not configured');
    expect(find.text('Disabled'), findsOneWidget);
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy Settings'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Server URL'),
      'ws://saved.test',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Group'), 'notes');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Proxy'), 'ws://saved.test@notes');
    expect(find.text('Disconnected'), findsOneWidget);
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Disable Transport'));
    await tester.tap(find.text('Disable Transport'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disable'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Proxy'), 'Not configured');
    expect(find.text('Disabled'), findsOneWidget);
  });

  testWidgets('transport read failure permits retry', (tester) async {
    final peering = (await _controlled())
      ..read = () async => throw Exception('private data');
    final system = _system(peering);
    await tester.pumpWidget(
      _screen(system, _application(system), transports: true),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not load transport settings.'), findsOneWidget);
    expect(find.textContaining('private data'), findsNothing);
    peering.read = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Not configured'), findsOneWidget);
  });

  testWidgets('proxy status follows live connection states', (tester) async {
    final peering = await TestPeering().ready();
    await peering.updateProxyTransport(
      ProxyTransportConfig(url: 'ws://server.test', group: 'notes'),
    );
    final coordinator = _FakeCoordinator();
    addTearDown(coordinator.updates.close);
    await tester.pumpWidget(
      NoteSyncProvider(
        coordinator: coordinator,
        restartSync: () async {},
        child: MaterialApp(home: TransportsScreen(peering: peering)),
      ),
    );
    await tester.pumpAndSettle();
    for (final (state, expected) in [
      (SyncConnectionState.idle, 'Disconnected'),
      (SyncConnectionState.connecting, 'Connecting'),
      (SyncConnectionState.reconnecting, 'Error'),
      (SyncConnectionState.connected, 'Connected'),
      (SyncConnectionState.closed, 'Disconnected'),
    ]) {
      coordinator.updates.add(SyncSnapshot(connection: state));
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
    }
    coordinator.updates.add(
      SyncSnapshot(
        connection: SyncConnectionState.connected,
        lastFailure: 'Sync command replication failed',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Error'), findsNothing);
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Connection'), 'Idle');
    expect(
      tester.getTopLeft(find.text('Connection')).dy,
      lessThan(tester.getTopLeft(find.text('Latest failure')).dy),
    );
    expect(
      tester.getTopLeft(find.text('Latest failure')).dy,
      lessThan(
        tester.getTopLeft(find.widgetWithText(TextField, 'Server URL')).dy,
      ),
    );
    for (final (state, expected) in [
      (SyncConnectionState.idle, 'Idle'),
      (SyncConnectionState.connecting, 'Connecting'),
      (SyncConnectionState.connected, 'Connected'),
      (SyncConnectionState.reconnecting, 'Reconnecting'),
      (SyncConnectionState.closed, 'Closed'),
    ]) {
      coordinator.updates.add(SyncSnapshot(connection: state));
      await tester.pumpAndSettle();
      expect(_value(tester, 'Connection'), expected);
    }
    expect(find.text('None'), findsOneWidget);
    coordinator.updates.add(
      SyncSnapshot(
        connection: SyncConnectionState.reconnecting,
        lastFailure: 'Sync transport failed',
        lastFailureAt: DateTime(2026, 10, 8, 12, 34, 56),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sync transport failed'), findsOneWidget);
    expect(find.text('2026-10-08 12:34:56'), findsOneWidget);
    final replacement = _FakeCoordinator();
    addTearDown(replacement.updates.close);
    await tester.pumpWidget(
      NoteSyncProvider(
        coordinator: replacement,
        restartSync: () async {},
        child: MaterialApp(home: TransportsScreen(peering: peering)),
      ),
    );
    await tester.pumpAndSettle();
    expect(_value(tester, 'Connection'), 'Idle');
    expect(find.text('None'), findsOneWidget);
    expect(find.text('Sync transport failed'), findsNothing);
  });

  for (final (eventPosition, commandPosition, events, commands) in [
    (-1, -1, '0', '0'),
    (0, 0, '1', '1'),
    (4, 1, '5', '2'),
  ]) {
    testWidgets(
      'store log positions $eventPosition/$commandPosition determine counts',
      (tester) async {
        final store = _ControlledEventStore()
          ..readState = () async => EventDatabaseState(
            lastEventLogPosition: eventPosition,
            lastCommandLogPosition: commandPosition,
            logVersion: CommandDependency(),
          );
        final system = await testSystem(syncEnabled: false, eventStore: store);
        await tester.pumpWidget(_screen(system, _application(system)));
        await tester.pumpAndSettle();

        expect(_value(tester, 'Event Count'), events);
        expect(_value(tester, 'Command Count'), commands);
      },
    );
  }

  testWidgets('pending store state keeps event and command counts loading', (
    tester,
  ) async {
    final pending = Completer<EventDatabaseState>();
    final store = _ControlledEventStore()..readState = () => pending.future;
    final system = await testSystem(syncEnabled: false, eventStore: store);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Event Count'), 'Loading…');
    expect(_value(tester, 'Command Count'), 'Loading…');
    pending.complete(
      EventDatabaseState(
        lastEventLogPosition: 2,
        lastCommandLogPosition: 1,
        logVersion: CommandDependency(),
      ),
    );
    await tester.pumpAndSettle();
    expect(_value(tester, 'Event Count'), '3');
    expect(_value(tester, 'Command Count'), '2');
  });

  testWidgets('store state failure shows generic count errors', (tester) async {
    final store = _ControlledEventStore()
      ..readState = () async => throw Exception('private store data');
    final system = await testSystem(syncEnabled: false, eventStore: store);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Event Count'), 'Could not load settings');
    expect(_value(tester, 'Command Count'), 'Could not load settings');
    expect(find.textContaining('private store data'), findsNothing);
  });
}

NoteSystem _system(TestPeering peering) => NoteSystem(
  identity: StaticKeyPair(publicKey: peering.key),
  peering: peering,
  eventStore: MemoryEventStore(),
);

NotesApp _application(NoteSystem system, {String actor = 'local'}) => NotesApp(
  cqrsRuntime: CqrsRuntime(
    idGenerator: IdGeneratorSequential(),
    eventStore: system.eventStore,
    actor: actor,
    timeProvider: FakeTimeProviderStatic.zero(),
  ),
  fts: NoopFts(),
  logger: const NoopLogger(),
);

Widget _screen(
  NoteSystem system,
  NotesApp application, {
  bool systemSettings = true,
  bool transports = false,
}) => NoteBootstrapProvider(
  bootstrap: NoteBootstrap(
    logger: const NoopLogger(),
    timeProvider: FakeTimeProviderStatic.zero(),
  ),
  supportDirectory: FakeSupportDirectory(),
  child: NotesAppProvider(
    application: application,
    child: NoteSystemProvider(
      system: system,
      child: NoteSyncProvider(
        restartSync: () async {},
        child: MaterialApp(
          home: transports
              ? TransportsScreen(peering: system.peering)
              : systemSettings
              ? SystemSettingsScreen(key: ValueKey(systemSettings))
              : const SettingsScreen(),
        ),
      ),
    ),
  ),
);

String _value(WidgetTester tester, String label) {
  final subtitle = tester
      .widget<ListTile>(find.widgetWithText(ListTile, label))
      .subtitle!;
  return subtitle is Text ? subtitle.data! : (subtitle as SelectableText).data!;
}

Future<_ControlledPeering> _controlled() async {
  final peering = _ControlledPeering();
  await peering.ready();
  return peering;
}

class _ControlledPeering extends TestPeering {
  Future<void> Function()? read;
  int reads = 0;
  @override
  Future<TransportQuery> get transport async {
    reads++;
    await read?.call();
    return super.transport;
  }
}

class _ControlledEventStore extends MemoryEventStore {
  Future<EventDatabaseState> Function()? readState;

  @override
  Future<EventDatabaseState> getState() =>
      readState?.call() ?? super.getState();
}

class _FakeCoordinator extends Fake implements SyncCoordinator {
  final updates = StreamController<SyncSnapshot>.broadcast();

  @override
  SyncSnapshot get snapshot =>
      SyncSnapshot(connection: SyncConnectionState.idle);

  @override
  Stream<SyncSnapshot> get changes => updates.stream;
}
