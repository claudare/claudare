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
    expect(find.byType(ListTile), findsNWidgets(3));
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
    for (final label in ['Transport', 'Event Count', 'Command Count']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Device public key'), findsNothing);
    expect(find.text('Peers'), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    expect(_value(tester, 'Active Note Count'), '1');
  });

  testWidgets('system read failures leave the main app statistic available', (
    tester,
  ) async {
    final peering = (await _controlled())
      ..read = () async => throw Exception('private data');
    final system = _system(peering);
    await tester.pumpWidget(
      _screen(system, _application(system), systemSettings: false),
    );
    await tester.pumpAndSettle();

    expect(_value(tester, 'Active Note Count'), '0');
    expect(peering.reads, 0);
    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Transport'), 'Could not load settings');
  });

  testWidgets('enabled transport displays URL at group', (tester) async {
    final peering = (await _controlled());
    await peering.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://example.test/notes', group: '001-notes'),
    );
    final system = _system(peering);
    final application = _application(system);
    await tester.pumpWidget(_screen(system, application));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), 'wss://example.test/notes @ 001-notes');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('missing enabled flag displays disabled transport', (
    tester,
  ) async {
    final system = await testSystem(syncEnabled: false);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), 'Disabled');
  });

  testWidgets('pending reads keep all data loading and reset available', (
    tester,
  ) async {
    final pending = Completer<void>();
    final peering = (await _controlled())..read = () => pending.future;
    final system = _system(peering);
    final application = _application(system);
    await application.command.createNote(application.generateNoteId());
    await tester.pumpWidget(_screen(system, application));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), 'Loading…');
    expect(_value(tester, 'Event Count'), 'Loading…');
    expect(_value(tester, 'Command Count'), 'Loading…');
    expect(find.widgetWithText(ListTile, 'Loading…'), findsNWidgets(3));
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, 'Transport')).onTap,
      isNull,
    );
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
    await tester.tap(find.text('Reset database'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    pending.complete();
    await tester.pumpAndSettle();
    expect(_value(tester, 'Transport'), 'Disabled');
    expect(_value(tester, 'Event Count'), '1');
    expect(_value(tester, 'Command Count'), '1');
  });

  testWidgets('read failures show one error state and leave reset available', (
    tester,
  ) async {
    final peering = (await _controlled())
      ..read = () async => throw Exception('private settings data');
    final system = _system(peering);
    final application = _application(system);
    await application.command.createNote(application.generateNoteId());
    await tester.pumpWidget(_screen(system, application));
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), 'Could not load settings');
    expect(find.textContaining('private settings data'), findsNothing);
    expect(
      find.widgetWithText(ListTile, 'Could not load settings'),
      findsNWidgets(3),
    );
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
    await tester.tap(find.text('Reset database'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('widget rebuilds reload the saved settings', (tester) async {
    final peering = (await _controlled());
    await peering.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://saved.test', group: 'before'),
    );
    final system = _system(peering);
    final application = _application(system);
    await tester.pumpWidget(_screen(system, application));
    await tester.pumpAndSettle();
    expect(peering.reads, 1);
    expect(_value(tester, 'Transport'), 'wss://saved.test @ before');

    await peering.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://saved.test', group: 'after'),
    );
    await tester.pumpWidget(_screen(system, application));
    await tester.pumpAndSettle();

    expect(peering.reads, 2);
    expect(_value(tester, 'Transport'), 'wss://saved.test @ after');
  });

  testWidgets('a replacement system discards late results from old reads', (
    tester,
  ) async {
    final pending = Completer<void>();
    final oldKv = (await _controlled())..read = () => pending.future;
    final oldSystem = _system(oldKv);
    final application = _application(oldSystem);
    await tester.pumpWidget(_screen(oldSystem, application));
    await tester.pumpAndSettle();

    final newKv = (await _controlled());
    await newKv.updateProxyTransport(
      ProxyTransportConfig(url: 'wss://new.test', group: 'new group'),
    );
    final newSystem = _system(newKv);
    await tester.pumpWidget(_screen(newSystem, application));
    await tester.pumpAndSettle();
    expect(_value(tester, 'Transport'), 'wss://new.test @ new group');

    pending.complete();
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), 'wss://new.test @ new group');
    expect(find.text('old value'), findsNothing);
    expect(newKv.reads, 1);
  });

  testWidgets('long device and server values wrap on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final url = 'wss://example.test/${'long-path/' * 12}';
    final peering = await TestPeering().ready();
    await peering.updateProxyTransport(
      ProxyTransportConfig(url: url, group: 'notes'),
    );
    final system = _system(peering);
    final actor = PublicKey.staticValue(42).toString();
    await tester.pumpWidget(
      _screen(system, _application(system, actor: actor)),
    );
    await tester.pumpAndSettle();

    expect(_value(tester, 'Transport'), '$url @ notes');
    expect(tester.takeException(), isNull);
  });

  testWidgets('returning after saving transport refreshes System settings', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final system = _system(peering);
    await tester.pumpWidget(_screen(system, _application(system)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Transport'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Server URL'),
      'ws://saved.test',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Group'), 'notes');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Transport settings'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('System'), findsOneWidget);
    expect(_value(tester, 'Transport'), 'ws://saved.test @ notes');
    expect((await peering.transport).proxyConfig().url, 'ws://saved.test');
    expect((await peering.transport).proxyConfig().group, 'notes');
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
          home: systemSettings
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
