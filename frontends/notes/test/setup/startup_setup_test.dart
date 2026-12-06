import 'package:claudare_logging/claudare_logging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:notes_app/notes_app.dart';
import 'package:notes/application/note_bootstrap.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/application/notes_app_provider.dart';
import 'package:notes/application/note_system.dart';
import 'package:notes/main.dart';
import 'package:notes/screens/home/home_screen.dart';
import 'package:notes/screens/setup/device_setup.dart';
import 'package:notes/screens/setup/sync_setup.dart';
import 'package:time_provider/time_provider.dart';
import 'package:sync/sync.dart';

import 'setup_test_helpers.dart';
import '../sync_test_transport.dart';

import '../support/queries.dart';

void main() {
  testWidgets(
    'saving transport settings replaces replication and preserves Notes',
    (tester) async {
      final system = await testSystem();
      final bootstrap = _SetupBootstrap(system);
      await tester.pumpWidget(
        MyApp(bootstrap: bootstrap, supportDirectory: FakeSupportDirectory()),
      );
      await tester.pumpAndSettle();
      final previous = bootstrap.syncCoordinator!;
      final application = NotesAppProvider.of(
        tester.element(find.byType(HomeScreen)),
      );
      await application.command.createNote('retained-note');
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transports'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxy'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Group'),
        'changed',
      );
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(previous.snapshot.connection, SyncConnectionState.closed);
      expect(bootstrap.syncCoordinator, isNot(same(previous)));
      expect(find.text('Proxy Settings'), findsOneWidget);
      final context = tester.element(find.text('Proxy Settings'));
      expect(
        NoteSyncProvider.of(context).coordinator,
        same(bootstrap.syncCoordinator),
      );
      expect(NotesAppProvider.of(context), same(application));
      expect(await readWidgetNoteList(tester, application), hasLength(1));
      expect((await system.peering.transport).proxyConfig().group, 'changed');
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Connected'), findsOneWidget);
    },
  );

  for (final initiallyEnabled in [false, true]) {
    testWidgets('Save applies enabled change from $initiallyEnabled', (
      tester,
    ) async {
      final system = await testSystem(syncEnabled: initiallyEnabled);
      final bootstrap = _SetupBootstrap(system);
      await tester.pumpWidget(
        MyApp(bootstrap: bootstrap, supportDirectory: FakeSupportDirectory()),
      );
      await tester.pumpAndSettle();
      final previous = bootstrap.syncCoordinator;
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.settings));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Transports'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxy'));
      await tester.pumpAndSettle();
      if (initiallyEnabled) {
        await tester.ensureVisible(find.text('Disable proxy transport'));
        await tester.tap(find.text('Disable proxy transport'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Disable'));
      } else {
        await tester.enterText(
          find.widgetWithText(TextField, 'Server URL'),
          'ws://localhost:7000',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Group'),
          'notes',
        );
        await tester.pump();
        await tester.tap(find.text('Save'));
      }
      await tester.pumpAndSettle();
      expect(
        (await system.peering.transport).proxyConfig().isDefined,
        !initiallyEnabled,
      );
      if (initiallyEnabled) {
        expect(previous!.snapshot.connection, SyncConnectionState.closed);
        expect(bootstrap.syncCoordinator, isNull);
      } else {
        expect(bootstrap.syncCoordinator, isNotNull);
      }
      expect(find.text('Proxy Settings'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(
        find.text(initiallyEnabled ? 'Disabled' : 'Connected'),
        findsOneWidget,
      );
    });
  }

  for (final skip in [true, false]) {
    testWidgets(
      'registration followed by sync setup and relaunch with skip=$skip',
      (tester) async {
        final system = await testSystem(actor: false);
        Future<void> launch() async {
          await tester.pumpWidget(
            MyApp(
              bootstrap: _SetupBootstrap(system),
              supportDirectory: FakeSupportDirectory(),
            ),
          );
          await tester.pumpAndSettle();
        }

        await launch();
        expect(find.byType(DeviceSetup), findsOneWidget);
        await tester.enterText(
          find.widgetWithText(TextField, 'Device name'),
          ' Laptop ',
        );
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect((await system.peering.membership).ownPeer()!.name, 'Laptop');
        expect(find.byType(SyncSetup), findsOneWidget);
        await tester.tap(find.text(skip ? 'Skip' : 'Continue'));
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsOneWidget);
        expect((await system.peering.transport).proxyConfig().isDefined, !skip);
        await launch();
        expect(find.byType(HomeScreen), findsOneWidget);
      },
    );
  }
}

class _SetupBootstrap extends NoteBootstrap {
  final NoteSystem system;
  int eventInitializations = 0;
  String? writer;

  _SetupBootstrap(this.system)
    : super(
        logger: const NoopLogger(),
        timeProvider: FakeTimeProviderStatic.zero(),
        createTransport: ({required url, required actor, required group}) =>
            TestTransport(),
      );

  @override
  Future<NoteSystem> initializeSystem({required String dbFilepath}) async =>
      system;

  @override
  Future<NotesApp> initialize({required NoteSystem system}) async {
    eventInitializations++;
    writer = system.identity.publicKey.toString();
    final application = await super.initialize(system: system);
    await application.query.searchReady;
    return application;
  }
}
