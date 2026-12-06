import 'setup/setup_test_helpers.dart';

import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/settings/peers_screen.dart';
import 'package:peering/peering.dart';

void main() {
  testWidgets('adding a peer offers only a public key field', (
    tester,
  ) async {
    await _show(tester, await TestPeering().ready());

    expect(find.text('No peers'), findsOneWidget);
    expect(_field(tester, 'Public key').controller!.text, '');
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Save'), findsNothing);
    expect(find.text('Edit'), findsNothing);
  });

  testWidgets('stored peers display read-only keys in store order', (
    tester,
  ) async {
    final identities = await TestPeering().ready();
    for (final value in [256, 2, 1]) {
      await identities.acceptPeer(PublicKey.staticValue(value));
    }
    await _show(tester, identities);

    final keys = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((widget) => widget.data)
        .toList();
    expect(keys, [
      for (final value in [256, 2, 1]) PublicKey.staticValue(value).toString(),
    ]);
    expect(find.text('Remove'), findsNWidgets(3));
  });

  testWidgets('adding a trimmed key persists immediately and clears input', (
    tester,
  ) async {
    final identities = await TestPeering().ready();
    final key = PublicKey.staticValue(42);
    await _show(tester, identities);
    await tester.enterText(
      find.widgetWithText(TextField, 'Public key'),
      ' ${key.toString()} ',
    );
    await _tap(tester, 'Add');

    expect(((await identities.membership).activePeers()), [key]);
    expect(find.text(key.toString()), findsOneWidget);
    expect(_field(tester, 'Public key').controller!.text, '');
    expect(find.text('Peers'), findsOneWidget);
    expect(find.text('No peers'), findsNothing);
  });

  for (final value in ['', '0-invalid', '1', '1' * 33]) {
    testWidgets('invalid public key "$value" is rejected', (tester) async {
      final identities = await TestPeering().ready();
      await _show(tester, identities);
      await tester.enterText(
        find.widgetWithText(TextField, 'Public key'),
        value,
      );
      await _tap(tester, 'Add');

      expect(find.text('Enter a valid public key'), findsOneWidget);
      expect((await identities.membership).activePeers(), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('duplicate peer is rejected without adding another identity', (
    tester,
  ) async {
    final identities = await TestPeering().ready();
    final key = PublicKey.staticValue(42);
    await identities.acceptPeer(key);
    await _show(tester, identities);
    await tester.enterText(
      find.widgetWithText(TextField, 'Public key'),
      key.toString(),
    );
    await _tap(tester, 'Add');

    expect(find.text('Peer already exists'), findsOneWidget);
    expect((await identities.membership).activePeers(), hasLength(1));
  });

  testWidgets('Remove immediately deletes only the selected peer', (
    tester,
  ) async {
    final identities = await TestPeering().ready();
    final key = PublicKey.staticValue(42);
    final other = PublicKey.staticValue(43);
    for (final peer in [key, other]) {
      await identities.acceptPeer(peer);
    }
    await _show(tester, identities);
    await tester.tap(_remove(key));
    await tester.pumpAndSettle();

    expect(((await identities.membership).activePeers()), [other]);
    expect((await identities.membership).ownPeer()!.actor, identities.key);
    expect(find.text(key.toString()), findsNothing);
    expect(find.text(other.toString()), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Peers'), findsOneWidget);
  });

  testWidgets('adding a peer preserves the local identity', (tester) async {
    final identities = await TestPeering().ready();
    await _show(tester, identities);
    await tester.enterText(
      find.widgetWithText(TextField, 'Public key'),
      PublicKey.staticValue(43).toString(),
    );
    await _tap(tester, 'Add');

    expect((await identities.membership).ownPeer()!.actor, identities.key);
  });

  for (final removed in [false, true]) {
    testWidgets('rejects adding a ${removed ? "removed" : "local"} device', (
      tester,
    ) async {
      final peering = await TestPeering().ready();
      final key = removed ? PublicKey.staticValue(22) : peering.key;
      if (removed) {
        await peering.acceptPeer(key);
        await peering.removePeer(key);
      }
      await _show(tester, peering);
      await tester.enterText(
        find.widgetWithText(TextField, 'Public key'),
        key.toString(),
      );
      await _tap(tester, 'Add');
      expect(find.text('Peer already exists'), findsOneWidget);
      expect((await peering.membership).activePeers(), isEmpty);
    });
  }

  testWidgets('removing the last peer displays empty state', (tester) async {
    final identities = await TestPeering().ready();
    final key = PublicKey.staticValue(42);
    await identities.acceptPeer(key);
    await _show(tester, identities);
    await tester.tap(_remove(key));
    await tester.pumpAndSettle();

    expect(find.text('No peers'), findsOneWidget);
    expect((await identities.membership).activePeers(), isEmpty);
  });

  testWidgets('pending reads disable mutation controls', (tester) async {
    final pending = Completer<void>();
    final identities = (await _controlled())..beforeRead = () => pending.future;
    await _show(tester, identities);

    expect(find.text('Loading…'), findsOneWidget);
    expect(_field(tester, 'Public key').enabled, isFalse);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Add'))
          .onPressed,
      isNull,
    );
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('No peers'), findsOneWidget);
    expect(_field(tester, 'Public key').enabled, isTrue);
  });

  testWidgets('load failure shows generic error and permits retry', (
    tester,
  ) async {
    final identities = (await _controlled())
      ..beforeRead = () async => throw Exception('private data');
    await _show(tester, identities);

    expect(find.text('Could not load peers. Try again.'), findsOneWidget);
    expect(find.textContaining('private data'), findsNothing);
    expect(_field(tester, 'Public key').enabled, isFalse);
    identities.beforeRead = null;
    await _tap(tester, 'Retry');
    expect(find.text('No peers'), findsOneWidget);
    expect(_field(tester, 'Public key').enabled, isTrue);
  });

  for (final remove in [false, true]) {
    testWidgets('pending mutation blocks repeated actions for remove=$remove', (
      tester,
    ) async {
      final identities = (await _controlled());
      final key = PublicKey.staticValue(42);
      if (remove) await identities.acceptPeer(key);
      final pending = Completer<void>();
      identities.beforeWrite = () => pending.future;
      await _show(tester, identities);
      if (remove) {
        await tester.tap(_remove(key));
      } else {
        await tester.enterText(
          find.widgetWithText(TextField, 'Public key'),
          key.toString(),
        );
        await tester.tap(find.text('Add'));
      }
      await tester.pump();

      expect(_field(tester, 'Public key').enabled, isFalse);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Add'))
            .onPressed,
        isNull,
      );
      if (remove) {
        expect(tester.widget<TextButton>(_remove(key)).onPressed, isNull);
      }
      pending.complete();
      await tester.pumpAndSettle();
      expect(
        (await identities.membership).activePeers(),
        hasLength(remove ? 0 : 1),
      );
      expect(_field(tester, 'Public key').enabled, isTrue);
    });

    testWidgets(
      'failed mutation preserves data and permits retry for remove=$remove',
      (tester) async {
        final identities = (await _controlled());
        final key = PublicKey.staticValue(42);
        if (remove) await identities.acceptPeer(key);
        identities.beforeWrite = () async => throw Exception('private data');
        await _show(tester, identities);
        if (remove) {
          await tester.tap(_remove(key));
          await tester.pumpAndSettle();
        } else {
          await tester.enterText(
            find.widgetWithText(TextField, 'Public key'),
            key.toString(),
          );
          await _tap(tester, 'Add');
        }

        expect(
          find.text(
            remove
                ? 'Could not remove peer. Try again.'
                : 'Could not add peer. Try again.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('private data'), findsNothing);
        expect(
          (await identities.membership).activePeers(),
          hasLength(remove ? 1 : 0),
        );
        if (!remove) {
          expect(_field(tester, 'Public key').controller!.text, key.toString());
        }
        identities.beforeWrite = null;
        if (remove) {
          await tester.tap(_remove(key));
          await tester.pumpAndSettle();
        } else {
          await _tap(tester, 'Add');
        }
        expect(
          (await identities.membership).activePeers(),
          hasLength(remove ? 0 : 1),
        );
      },
    );
  }
}

Future<void> _show(WidgetTester tester, Peering identities) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => PeersScreen(peering: identities),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, 'Open');
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

TextField _field(WidgetTester tester, String label) =>
    tester.widget<TextField>(find.widgetWithText(TextField, label));

Finder _remove(PublicKey key) => find.descendant(
  of: find.byKey(ValueKey(key)),
  matching: find.widgetWithText(TextButton, 'Remove'),
);

Future<_ControlledIdentities> _controlled() async {
  final peering = _ControlledIdentities();
  await peering.ready();
  return peering;
}

class _ControlledIdentities extends TestPeering {
  Future<void> Function()? beforeRead;
  Future<void> Function()? beforeWrite;

  @override
  Future<MembershipQuery> get membership async {
    await beforeRead?.call();
    return super.membership;
  }

  @override
  Future<void> acceptPeer(PublicKey identity) async {
    await beforeWrite?.call();
    await super.acceptPeer(identity);
  }

  @override
  Future<void> removePeer(PublicKey key) async {
    await beforeWrite?.call();
    await super.removePeer(key);
  }
}
