import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'setup/setup_test_helpers.dart';

import 'package:peering/peering.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/proxy_settings_screen.dart';

void main() {
  for (final (preset, url) in [
    ('Local Development', 'ws://localhost:7000'),
    ('Production', 'wss://proxy.claudare.org'),
  ]) {
    testWidgets('$preset updates settings draft until Save', (tester) async {
      final peering = await TestPeering().ready();
      await peering.updateProxyTransport(
        ProxyTransportConfig(url: 'wss://before.test', group: 'notes'),
      );
      await _show(tester, peering, url: 'wss://before.test', group: 'notes');
      await tester.tap(find.text(preset));
      await tester.pump();
      expect(_field(tester, 'Server URL').controller!.text, url);
      expect(_field(tester, 'Group').controller!.text, 'notes');
      expect((await peering.transport).proxyConfig().url, 'wss://before.test');
      expect(find.text('Restart required'), findsNothing);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((await peering.transport).proxyConfig().url, url);
      expect((await peering.transport).proxyConfig().group, 'notes');
      expect((await peering.transport).proxyConfig().isDefined, isTrue);
      expect(find.text('Proxy Settings'), findsOneWidget);
    });

    testWidgets('$preset allows custom settings URL edits', (tester) async {
      final peering = await TestPeering().ready();
      await _show(tester, peering);
      await tester.tap(find.text(preset));
      await tester.pump();
      await _edit(tester, url: 'wss://custom.test', group: 'notes');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((await peering.transport).proxyConfig().url, 'wss://custom.test');
    });

    for (final success in [true, false]) {
      testWidgets('$preset clears connection result $success', (tester) async {
        await _show(
          tester,
          await TestPeering().ready(),
          url: 'ws://before.test',
          group: 'notes',
          check: (_) async => success,
        );
        await tester.ensureVisible(find.text('Test connection'));
        await tester.tap(find.text('Test connection'));
        await tester.pumpAndSettle();
        expect(
          find.text(success ? 'Connection successful' : 'Connection failed'),
          findsOneWidget,
        );
        await tester.tap(find.text(preset));
        await tester.pump();
        expect(find.textContaining('Connection '), findsNothing);
        expect(_testTile(tester).subtitle, isNull);
      });
    }

    testWidgets('$preset discards pending connection result', (tester) async {
      final pending = Completer<bool>();
      await _show(
        tester,
        await TestPeering().ready(),
        url: 'ws://before.test',
        group: 'notes',
        check: (_) => pending.future,
      );
      await tester.ensureVisible(find.text('Test connection'));
      await tester.tap(find.text('Test connection'));
      await tester.pump();
      await tester.tap(find.text(preset));
      await tester.pump();
      expect(_field(tester, 'Server URL').controller!.text, url);
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(find.textContaining('Connection '), findsNothing);
      expect(_testTile(tester).subtitle, isNull);
    });

    testWidgets('$preset clears settings save error', (tester) async {
      final peering = (await _controlled())
        ..beforeWrite = () async => throw Exception('save failed');
      await _show(tester, peering);
      await _edit(tester, url: 'ws://changed.test', group: 'notes');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not save transport settings. Try again.'),
        findsOneWidget,
      );
      await tester.tap(find.text(preset));
      await tester.pump();
      expect(
        find.text('Could not save transport settings. Try again.'),
        findsNothing,
      );
      expect((await peering.transport).proxyConfig().isDefined, isFalse);
    });
  }

  testWidgets('Save persists settings before restarting replication', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    var restarts = 0;
    await _show(
      tester,
      peering,
      url: 'ws://before.test',
      group: 'old',
      restartSync: () async {
        expect((await peering.transport).proxyConfig().url, 'ws://after.test');
        expect((await peering.transport).proxyConfig().group, 'new');
        restarts++;
      },
    );
    expect(_button(tester, 'Save').onPressed, isNull);
    await _edit(tester, url: 'ws://changed.test', group: 'old');
    expect(_button(tester, 'Save').onPressed, isNotNull);
    await _edit(tester, url: 'ws://before.test', group: 'old');
    expect(_button(tester, 'Save').onPressed, isNull);
    await _edit(tester, url: 'ws://after.test', group: 'new');
    expect(find.text('Restart required'), findsNothing);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((await peering.transport).proxyConfig().url, 'ws://after.test');
    expect((await peering.transport).proxyConfig().group, 'new');
    expect(restarts, 1);
    expect(find.text('Proxy Settings'), findsOneWidget);
    expect(_button(tester, 'Save').onPressed, isNull);
    expect(_field(tester, 'Server URL').enabled, isTrue);
  });

  testWidgets('failed persistence does not restart replication', (
    tester,
  ) async {
    var restarts = 0;
    final peering = (await _controlled())
      ..beforeWrite = () async {
        throw Exception('save failed');
      };
    await _show(
      tester,
      peering,
      restartSync: () async {
        restarts++;
      },
    );
    await _edit(tester, url: 'ws://changed.test', group: 'notes');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Restart required'), findsNothing);
    expect(restarts, 0);
    expect(
      find.text('Could not save transport settings. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('failed replication restart permits retry after saving', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    var attempts = 0;
    await _show(
      tester,
      peering,
      restartSync: () async {
        if (++attempts == 1) throw Exception('private failure');
      },
    );
    await _edit(tester, url: 'ws://changed.test', group: 'notes');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((await peering.transport).proxyConfig().isDefined, isTrue);
    expect(
      find.text(
        'Settings saved, but replication could not be restarted. '
        'Try again.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('private failure'), findsNothing);
    expect(_button(tester, 'Save').onPressed, isNull);
    await tester.tap(find.text('Retry restart'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Proxy Settings'), findsOneWidget);
  });

  testWidgets(
    'pending replication restart blocks editing and back navigation',
    (tester) async {
      final pending = Completer<void>();
      await _show(
        tester,
        await TestPeering().ready(),
        restartSync: () => pending.future,
      );
      await _edit(tester, url: 'ws://changed.test', group: 'notes');
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(_field(tester, 'Server URL').enabled, isFalse);
      expect(_button(tester, 'Saving…').onPressed, isNull);
      await tester.tap(find.byTooltip('Back'));
      await tester.pump();
      expect(find.text('Proxy Settings'), findsOneWidget);
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('Proxy Settings'), findsOneWidget);
    },
  );

  testWidgets('missing settings produce empty editable fields', (tester) async {
    await _show(tester, await TestPeering().ready(), url: null, group: null);

    final connection = tester.widget<ListTile>(
      find.widgetWithText(ListTile, 'Connection'),
    );
    expect((connection.subtitle! as Text).data, 'Disabled');
    expect(find.text('None'), findsOneWidget);
    expect(_field(tester, 'Server URL').controller!.text, '');
    expect(_field(tester, 'Group').controller!.text, '');
    expect(_field(tester, 'Server URL').enabled, isTrue);
    expect(_field(tester, 'Group').enabled, isTrue);
    expect(_button(tester, 'Save').onPressed, isNull);
    await _edit(tester, url: 'ws://server.test', group: 'notes');
    expect(_button(tester, 'Save').onPressed, isNotNull);
    await _edit(tester, url: '', group: '');
    expect(_button(tester, 'Save').onPressed, isNull);
  });

  for (final (url, group, configured) in [
    ('', 'notes', false),
    ('invalid', 'notes', false),
    ('https://server.test', 'notes', false),
    ('ws://', 'notes', false),
    ('ws://server.test', '', false),
    ('ws://server.test', '   ', false),
    ('ws://server.test', 'notes-team', false),
    ('ws://server.test', 'é', false),
    ('ws://server.test', 'notes', true),
    ('wss://server.test', 'notes', true),
  ]) {
    testWidgets('draft eligibility for URL=$url, group="$group"', (
      tester,
    ) async {
      final peering = await TestPeering().ready();
      await _show(tester, peering);
      await _edit(tester, url: url, group: group);

      expect(_testTile(tester).onTap != null, configured);
      expect((await peering.transport).proxyConfig().isDefined, isFalse);
    });
  }

  testWidgets('disabling proxy clears its configuration', (tester) async {
    final peering = await TestPeering().ready();
    await peering.updateProxyTransport(
      ProxyTransportConfig(url: 'ws://example.test', group: 'notes'),
    );
    await _show(tester, peering, url: 'ws://example.test', group: 'notes');
    await tester.ensureVisible(find.text('Disable Transport'));
    await tester.tap(find.text('Disable Transport'));
    await tester.pumpAndSettle();
    expect(
      find.text('Disabling the transport may disable it on other devices.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await peering.transport).proxyConfig().isDefined, isTrue);
    await tester.tap(find.text('Disable Transport'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disable'));
    await tester.pumpAndSettle();
    expect((await peering.transport).proxyConfig().isDefined, isFalse);
    expect(_button(tester, 'Save').onPressed, isNull);
  });

  testWidgets('Save trims URL and preserves entered group', (tester) async {
    final peering = (await _controlled());
    await _show(tester, peering);
    await _edit(tester, url: ' ws://saved.test ', group: 'Notes01');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(peering.writes.single.url, 'ws://saved.test');
    expect(peering.writes.single.group, 'Notes01');
    expect(find.text('Proxy Settings'), findsOneWidget);
  });

  for (final (url, group, error) in [
    ('invalid', 'notes', 'Enter a ws or wss URL with a host'),
    ('ws://server.test', '', 'Use ASCII letters and digits only'),
    ('ws://server.test', 'notes-team', 'Use ASCII letters and digits only'),
  ]) {
    testWidgets('enabled transport rejects $error', (tester) async {
      final peering = await TestPeering().ready();
      await _show(tester, peering, url: 'ws://server.test', group: 'notes');
      await _edit(tester, url: url, group: group);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text(error), findsOneWidget);
      expect((await peering.transport).proxyConfig().isDefined, isFalse);
      await _edit(tester, url: 'ws://server.test', group: 'notes');
      expect(find.text(error), findsNothing);
    });
  }

  testWidgets('back navigation discards drafts', (tester) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _edit(tester, url: 'ws://draft.test', group: 'draft');
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect((await peering.transport).proxyConfig().isDefined, isFalse);
  });

  testWidgets('pending save blocks editing and repeated saves', (tester) async {
    final pending = Completer<void>();
    final peering = (await _controlled())..beforeWrite = () => pending.future;
    await _show(tester, peering);
    await _edit(tester, url: 'ws://changed.test', group: 'notes');
    await tester.tap(find.text('Save'));
    await tester.pump();

    expect(_field(tester, 'Server URL').enabled, isFalse);
    expect(_field(tester, 'Group').enabled, isFalse);
    expect(_button(tester, 'Saving…').onPressed, isNull);
    for (final preset in ['Local Development', 'Production']) {
      expect(_button(tester, preset).onPressed, isNull);
    }
    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    expect(find.text('Proxy Settings'), findsOneWidget);
    pending.complete();
    await tester.pumpAndSettle();
    expect(peering.writes, hasLength(1));
    expect(find.text('Proxy Settings'), findsOneWidget);
  });

  testWidgets('save failure shows generic error and permits retry', (
    tester,
  ) async {
    final peering = (await _controlled())
      ..beforeWrite = () async => throw Exception('private data');
    await _show(tester, peering);
    await _edit(tester, url: 'ws://changed.test', group: 'notes');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(
      find.text('Could not save transport settings. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('private data'), findsNothing);
    expect((await peering.transport).proxyConfig().isDefined, isFalse);
    peering.beforeWrite = null;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((await peering.transport).proxyConfig().isDefined, isTrue);
  });

  for (final (server, health) in [
    (
      'ws://server.test:7000/proxy?x=1#fragment',
      'http://server.test:7000/health',
    ),
    ('wss://server.test/proxy', 'https://server.test/health'),
    ('wss://server.test:8443/proxy', 'https://server.test:8443/health'),
  ]) {
    testWidgets('health URL for $server', (tester) async {
      Uri? requested;
      final peering = await TestPeering().ready();
      await _show(
        tester,
        peering,
        url: server,
        group: 'notes',
        check: (uri) async {
          requested = uri;
          return true;
        },
      );
      await tester.ensureVisible(find.text('Test connection'));
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();

      expect(requested.toString(), health);
      expect((await peering.transport).proxyConfig().isDefined, isFalse);
    });
  }

  for (final success in [true, false]) {
    testWidgets('connection result $success appears in the tile', (
      tester,
    ) async {
      await _show(
        tester,
        await TestPeering().ready(),
        url: 'ws://server.test',
        group: 'notes',
        check: (_) async => success,
      );
      await tester.ensureVisible(find.text('Test connection'));
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();

      expect(
        find.text(success ? 'Connection successful' : 'Connection failed'),
        findsOneWidget,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Group'),
        'changed',
      );
      await tester.pump();
      expect(_testTile(tester).subtitle, isNull);
      expect(find.textContaining('Connection '), findsNothing);
    });
  }

  testWidgets('connection exceptions display generic failure', (tester) async {
    await _show(
      tester,
      await TestPeering().ready(),
      url: 'ws://server.test',
      group: 'notes',
      check: (_) async => throw Exception('private data'),
    );
    await tester.ensureVisible(find.text('Test connection'));
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();

    expect(find.text('Connection failed'), findsOneWidget);
    expect(find.textContaining('private data'), findsNothing);
  });

  for (final field in ['Server URL', 'Group']) {
    testWidgets('editing $field discards pending test result', (tester) async {
      final pending = Completer<bool>();
      await _show(
        tester,
        await TestPeering().ready(),
        url: 'ws://server.test',
        group: 'notes',
        check: (_) => pending.future,
      );
      await tester.ensureVisible(find.text('Test connection'));
      await tester.tap(find.text('Test connection'));
      await tester.pump();

      expect(_testTile(tester, label: 'Testing…').onTap, isNull);
      expect(_button(tester, 'Save').onPressed, isNull);
      await tester.enterText(find.widgetWithText(TextField, field), '');
      pending.complete(true);
      await tester.pumpAndSettle();

      expect(find.text('Connection successful'), findsNothing);
      expect(_testTile(tester).subtitle, isNull);
      expect(_testTile(tester).onTap, isNull);
      expect(_button(tester, 'Save').onPressed, isNotNull);
    });
  }

  testWidgets('closing screen discards pending test result', (tester) async {
    final pending = Completer<bool>();
    await _show(
      tester,
      await TestPeering().ready(),
      url: 'ws://server.test',
      group: 'notes',
      check: (_) => pending.future,
    );
    await tester.ensureVisible(find.text('Test connection'));
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    pending.complete(true);
    await tester.pumpAndSettle();

    expect(find.text('Proxy Settings'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _show(
  WidgetTester tester,
  Peering peering, {
  String? url = 'ws://default.test',
  String? group = 'notes',
  Future<bool> Function(Uri)? check,
  Future<void> Function()? restartSync,
}) async {
  await tester.pumpWidget(
    NoteSyncProvider(
      restartSync: restartSync ?? () async {},
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ProxySettingsScreen(
                    peering: peering,
                    config: url == null && group == null
                        ? ProxyTransportConfig.undefined()
                        : ProxyTransportConfig(url: url!, group: group!),
                    testConnection: check ?? (_) async => true,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Future<void> _edit(
  WidgetTester tester, {
  required String url,
  required String group,
}) async {
  await tester.enterText(find.widgetWithText(TextField, 'Server URL'), url);
  await tester.enterText(find.widgetWithText(TextField, 'Group'), group);
  await tester.pump();
}

TextField _field(WidgetTester tester, String label) =>
    tester.widget<TextField>(find.widgetWithText(TextField, label));

ListTile _testTile(WidgetTester tester, {String label = 'Test connection'}) =>
    tester.widget<ListTile>(find.widgetWithText(ListTile, label));

ButtonStyleButton _button(WidgetTester tester, String label) =>
    tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      ),
    );

Future<_ControlledPeering> _controlled() async {
  final peering = _ControlledPeering();
  await peering.ready();
  return peering;
}

class _ControlledPeering extends TestPeering {
  final writes = <ProxyTransportConfig>[];
  Future<void> Function()? beforeWrite;
  @override
  Future<void> updateProxyTransport(ProxyTransportConfig config) async {
    await beforeWrite?.call();
    writes.add(config);
    await super.updateProxyTransport(config);
  }
}
