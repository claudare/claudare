import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peering/peering.dart';
import 'package:notes/screens/setup/device_setup.dart';
import 'package:notes/screens/setup/sync_setup.dart';

import 'setup_test_helpers.dart';

void main() {
  Future<void> showSync(WidgetTester tester, Peering store) =>
      tester.pumpWidget(
        MaterialApp(
          home: SyncSetup(peering: store, onSaved: () {}),
        ),
      );
  testWidgets('empty device name keeps registration pending', (tester) async {
    final store = await TestPeering().ready(registered: false);
    await tester.pumpWidget(
      MaterialApp(
        home: DeviceSetup(peering: store, onSaved: () {}),
      ),
    );
    await tester.enterText(find.byType(TextField), '   ');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a device name'), findsOneWidget);
    expect(store.needsSetup, isTrue);
  });

  testWidgets('registration failure keeps the name available for retry', (
    tester,
  ) async {
    final store = _SetupStore();
    await store.ready(registered: false);
    store.saveError = Exception('failed');
    var saved = false;
    await tester.pumpWidget(
      MaterialApp(
        home: DeviceSetup(peering: store, onSaved: () => saved = true),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Laptop');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(store.needsSetup, isTrue);
    expect(saved, isFalse);
    expect(find.text('Could not register device. Try again.'), findsOneWidget);
    store.saveError = null;
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect((await store.membership).ownPeer()!.name, 'Laptop');
    expect(saved, isTrue);
  });

  testWidgets('server URL defaults to localhost', (tester) async {
    final store = await TestPeering().ready();
    await showSync(tester, store);
    expect(
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Replication server URL'),
          )
          .controller!
          .text,
      'ws://localhost:7000',
    );
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect((await store.transport).proxyConfig().url, 'ws://localhost:7000');
  });

  for (final (preset, url) in [
    ('Local Development', 'ws://localhost:7000'),
    ('Production', 'wss://proxy.claudare.org'),
  ]) {
    testWidgets('$preset updates setup draft until Continue', (tester) async {
      final store = await TestPeering().ready();
      String? savedUrl;
      await tester.pumpWidget(
        MaterialApp(
          home: SyncSetup(
            peering: store,
            initialServerUrl: 'wss://before.test',
            initialGroup: 'notes',
            onSaved: () => savedUrl = url,
          ),
        ),
      );
      await tester.tap(find.text(preset));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'Replication server URL'),
            )
            .controller!
            .text,
        url,
      );
      expect(savedUrl, isNull);
      expect((await store.transport).proxyConfig().isDefined, isFalse);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(savedUrl, url);
      expect((await store.transport).proxyConfig().url, url);
      expect((await store.transport).proxyConfig().group, 'notes');
      expect((await store.transport).proxyConfig().isDefined, isTrue);
    });

    testWidgets('$preset allows custom setup URL edits', (tester) async {
      final store = await TestPeering().ready();
      await showSync(tester, store);
      await tester.tap(find.text(preset));
      await tester.pump();
      await tester.enterText(
        find.widgetWithText(TextField, 'Replication server URL'),
        'wss://custom.test',
      );
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect((await store.transport).proxyConfig().url, 'wss://custom.test');
    });

    testWidgets('$preset clears setup URL validation error', (tester) async {
      await showSync(tester, await TestPeering().ready());
      await tester.enterText(
        find.widgetWithText(TextField, 'Replication server URL'),
        'invalid',
      );
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(find.text('Enter a ws or wss URL with a host'), findsOneWidget);
      await tester.tap(find.text(preset));
      await tester.pump();
      expect(find.text('Enter a ws or wss URL with a host'), findsNothing);
    });
  }

  testWidgets('group defaults to the string zero', (tester) async {
    final store = await TestPeering().ready();
    await showSync(tester, store);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, 'Group'))
          .controller!
          .text,
      '0',
    );
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect((await store.transport).proxyConfig().group, '0');
  });

  for (final group in ['NotesTeam', '001']) {
    testWidgets('saves group "$group" as a string', (tester) async {
      final store = await TestPeering().ready();
      String? savedGroup;
      await tester.pumpWidget(
        MaterialApp(
          home: SyncSetup(peering: store, onSaved: () => savedGroup = group),
        ),
      );
      await tester.enterText(find.widgetWithText(TextField, 'Group'), group);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect((await store.transport).proxyConfig().group, group);
      expect(savedGroup, group);
    });
  }

  for (final group in ['', ' ', 'notes-team', 'é']) {
    testWidgets('rejects invalid group "$group"', (tester) async {
      final store = await TestPeering().ready();
      await showSync(tester, store);
      await tester.enterText(find.widgetWithText(TextField, 'Group'), group);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Use ASCII letters and digits only'), findsOneWidget);
      expect((await store.transport).proxyConfig().isDefined, isFalse);
    });
  }

  for (final value in ['', 'http://localhost:7000', 'ws:', 'wss:///']) {
    testWidgets('server URL rejects "$value"', (tester) async {
      final store = await TestPeering().ready();
      await showSync(tester, store);
      await tester.enterText(
        find.widgetWithText(TextField, 'Replication server URL'),
        value,
      );
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a ws or wss URL with a host'), findsOneWidget);
      expect((await store.transport).proxyConfig().isDefined, isFalse);
    });
  }

  for (final scheme in ['ws', 'wss']) {
    testWidgets('server URL accepts and trims $scheme', (tester) async {
      final store = await TestPeering().ready();
      await showSync(tester, store);
      await tester.enterText(
        find.widgetWithText(TextField, 'Replication server URL'),
        '  $scheme://example.test:7000/path  ',
      );
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(
        (await store.transport).proxyConfig().url,
        '$scheme://example.test:7000/path',
      );
    });
  }

  for (final action in ['Continue', 'Skip']) {
    testWidgets('$action save failure permits retry without advancing', (
      tester,
    ) async {
      final store = (await _setupStore())..saveError = Exception('save failed');
      var advanced = false;
      await tester.pumpWidget(
        MaterialApp(
          home: SyncSetup(peering: store, onSaved: () => advanced = true),
        ),
      );
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(advanced, isFalse);
      expect(
        find.text('Could not save sync settings. Try again.'),
        findsOneWidget,
      );
      expect((await store.transport).proxyConfig().isDefined, isFalse);
      store.saveError = null;
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
    });

    testWidgets('$action submission waits for persistence', (tester) async {
      final pending = Completer<void>();
      final store = (await _setupStore())..saveDelay = pending.future;
      var advanced = false;
      await tester.pumpWidget(
        MaterialApp(
          home: SyncSetup(peering: store, onSaved: () => advanced = true),
        ),
      );
      await tester.tap(find.text(action));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(advanced, isFalse);
      expect((await store.transport).proxyConfig().isDefined, isFalse);
      for (final preset in ['Local Development', 'Production']) {
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, preset))
              .onPressed,
          isNull,
        );
      }
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Skip'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Group'))
            .enabled,
        isFalse,
      );
      pending.complete();
      await tester.pumpAndSettle();
      expect(advanced, isTrue);
    });
  }
}

Future<_SetupStore> _setupStore() async {
  final store = _SetupStore();
  await store.ready();
  return store;
}

class _SetupStore extends TestPeering {
  Exception? saveError;
  Future<void>? saveDelay;

  @override
  Future<void> selfRegister(String name) async {
    if (saveError != null) throw saveError!;
    await super.selfRegister(name);
  }

  @override
  Future<void> updateProxyTransport(ProxyTransportConfig config) async {
    await saveDelay;
    if (saveError != null) throw saveError!;
    await super.updateProxyTransport(config);
  }
}
