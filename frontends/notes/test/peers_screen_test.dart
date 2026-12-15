import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/devices_screen.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

import 'setup/setup_test_helpers.dart';

void main() {
  testWidgets('scanning a pairing code saves the peer and proxy', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    final message = PairingMessage(
      initiator: peer,
      name: 'Other device',
      relay: PairingRelayConfig(url: 'wss://example.test', group: 'notes'),
    );
    final barcode = await tester.runAsync(() async {
      final symbol = await const BarcodeWriter(BarcodeFormat.qrCode)
          .encodeBytes(message.toBytes());
      final image = await symbol.toImage();
      return const BarcodeReader().readPixels(
        PixelBuffer(image.pixels, width: image.width, height: image.height),
      );
    });
    expect(barcode?.bytes, message.toBytes());
    var restarts = 0;
    await tester.pumpWidget(
      NoteSyncProvider(
        restartSync: () async => restarts++,
        child: MaterialApp(home: DevicesScreen(peering: peering)),
      ),
    );
    await _tap(tester, 'Pair this device');
    await tester.tap(find.text('Scan QR code'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final scanner = tester.widget<BarcodeScanner>(find.byType(BarcodeScanner));
    scanner.onDetect!(
      BarcodeCapture(
        barcodes: [barcode!],
        imageSize: const Size(240, 240),
        time: DateTime.utc(2026),
      ),
    );
    await tester.pumpAndSettle();
    final proxy = (await peering.transport).proxyConfig();
    expect(proxy?.url, message.relay?.url);
    expect(proxy?.group, message.relay?.group);
    expect((await peering.membership).activePeers(), [peer]);
    expect(find.text(message.name), findsOneWidget);
    expect(restarts, 1);
    expect(find.text('Devices'), findsWidgets);
  });

  testWidgets('shows device tiles and pairing actions', (tester) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.acceptPeer(peer);
    await _show(tester, peering);

    expect(find.text('Pair another device'), findsOneWidget);
    expect(find.text('Pair this device'), findsOneWidget);
    expect(find.text('Test device'), findsOneWidget);
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text(peer.toString()), findsOneWidget);
  });

  testWidgets('cancelling the scanner leaves pairing available', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _tap(tester, 'Pair this device');
    await tester.tap(find.text('Scan QR code'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, 'Public key'), findsOneWidget);
    expect((await peering.membership).activePeers(), isEmpty);
    expect((await peering.transport).proxyConfig(), isNull);
  });

  testWidgets('copies this device public key', (tester) async {
    final peering = await TestPeering().ready();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _show(tester, peering);
    await _tap(tester, 'Pair another device');
    expect(find.text(peering.key.toString()), findsOneWidget);
    await _tap(tester, 'Copy');
    expect(copied, peering.key.toString());
  });

  testWidgets('shows a pairing code without a configured proxy', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _tap(tester, 'Pair another device');

    final qr = tester.widget<BarcodeView>(find.byType(BarcodeView));
    final message = PairingMessage.fromBytes(qr.bytes!);
    expect(message.initiator, peering.key);
    expect(message.name, 'Test device');
    expect(message.relay, isNull);
  });

  testWidgets('sizes the pairing QR code to the available width', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(368, 700));
    await _show(tester, peering);
    await _tap(tester, 'Pair another device');
    final qr = find.byType(BarcodeView);
    expect(tester.getSize(qr), const Size.square(320));

    await tester.binding.setSurfaceSize(const Size(800, 700));
    await tester.pumpAndSettle();
    expect(tester.getSize(qr), const Size.square(360));
  });

  testWidgets('updates peer status as sessions change', (tester) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.acceptPeer(peer);
    final coordinator = _FakeCoordinator();
    addTearDown(coordinator.updates.close);
    await tester.pumpWidget(
      NoteSyncProvider(
        coordinator: coordinator,
        restartSync: () async {},
        child: MaterialApp(home: DevicesScreen(peering: peering)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Disconnected'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(peer)));
    await tester.pumpAndSettle();
    expect(find.text('Connection'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Connection')).dy,
      lessThan(tester.getTopLeft(find.text('Actor ID')).dy),
    );
    coordinator.updates.add(
      SyncSnapshot(
        connection: SyncConnectionState.connected,
        activePeers: [peer.toString()],
        lastFailure: 'Other peer failed',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Other peer failed'), findsNothing);
    final replacement = _FakeCoordinator();
    addTearDown(replacement.updates.close);
    await tester.pumpWidget(
      NoteSyncProvider(
        coordinator: replacement,
        restartSync: () async {},
        child: MaterialApp(home: DevicesScreen(peering: peering)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Disconnected'), findsOneWidget);
    replacement.updates.add(
      SyncSnapshot(
        connection: SyncConnectionState.connected,
        activePeers: [peer.toString()],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    replacement.updates.add(
      SyncSnapshot(connection: SyncConnectionState.connected),
    );
    await tester.pumpAndSettle();
    expect(find.text('Disconnected'), findsOneWidget);
  });

  testWidgets('validates and adds a public key', (tester) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await _show(tester, peering);
    await _tap(tester, 'Pair this device');
    await _tap(tester, 'Add');
    expect(find.text('Enter a valid public key'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Public key'),
      ' $peer ',
    );
    await _tap(tester, 'Add');
    expect((await peering.membership).activePeers(), [peer]);
    expect(find.text(peer.toString()), findsOneWidget);
    await _tap(tester, 'Pair this device');
    await tester.enterText(
      find.widgetWithText(TextField, 'Public key'),
      peer.toString(),
    );
    await _tap(tester, 'Add');
    expect(find.text('Peer already exists'), findsOneWidget);
  });

  for (final remote in [false, true]) {
    testWidgets('renames ${remote ? 'remote' : 'local'} device', (
      tester,
    ) async {
      final peering = await TestPeering().ready();
      final peer = PublicKey.staticValue(42);
      if (remote) await peering.acceptPeer(peer);
      await _show(tester, peering);
      await tester.tap(find.byKey(ValueKey(remote ? peer : peering.key)));
      await tester.pumpAndSettle();
      expect(find.text('Actor ID'), findsOneWidget);
      if (remote) expect(find.text('Disconnected'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Save'))
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Device name'),
        '  ',
      );
      await _tap(tester, 'Save');
      expect(find.text('Enter a device name'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Device name'),
        'Renamed',
      );
      await _tap(tester, 'Save');
      expect(find.text('Renamed'), findsOneWidget);
      expect(
        (await peering.membership).getPeer(remote ? peer : peering.key)!.name,
        'Renamed',
      );
    });
  }

  testWidgets('removal requires confirmation and refreshes devices', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.acceptPeer(peer);
    await _show(tester, peering);
    await tester.tap(find.byKey(ValueKey(peer)));
    await tester.pumpAndSettle();
    await _tap(tester, 'Remove device');
    expect(find.textContaining('irreversible'), findsOneWidget);
    expect(find.textContaining('existing connection'), findsOneWidget);
    await _tap(tester, 'Cancel');
    expect((await peering.membership).activePeers(), [peer]);
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect((await peering.membership).activePeers(), isEmpty);
    expect(find.text(peer.toString()), findsNothing);
  });

  testWidgets('membership failure permits retry', (tester) async {
    final peering = _ControlledPeering();
    await peering.ready();
    peering.failRead = true;
    await _show(tester, peering);
    expect(find.text('Could not load devices. Try again.'), findsOneWidget);
    peering.failRead = false;
    await _tap(tester, 'Retry');
    expect(find.text('Test device'), findsOneWidget);
  });

  testWidgets('save failure preserves edited name and permits retry', (
    tester,
  ) async {
    final peering = _ControlledPeering();
    await peering.ready();
    await _show(tester, peering);
    await _tap(tester, 'Test device');
    await tester.enterText(
      find.widgetWithText(TextField, 'Device name'),
      'New name',
    );
    peering.failWrite = true;
    await _tap(tester, 'Save');
    expect(find.text('Could not save device. Try again.'), findsOneWidget);
    expect(find.text('New name'), findsOneWidget);
    peering.failWrite = false;
    await _tap(tester, 'Save');
    expect((await peering.membership).ownPeer()!.name, 'New name');
  });

  testWidgets('removal failure keeps device and permits retry', (tester) async {
    final peering = _ControlledPeering();
    await peering.ready();
    final peer = PublicKey.staticValue(42);
    await peering.acceptPeer(peer);
    await _show(tester, peering);
    await tester.tap(find.byKey(ValueKey(peer)));
    await tester.pumpAndSettle();
    peering.failWrite = true;
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect(find.text('Could not remove device. Try again.'), findsOneWidget);
    expect((await peering.membership).activePeers(), [peer]);
    peering.failWrite = false;
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect((await peering.membership).activePeers(), isEmpty);
  });
}

Future<void> _show(WidgetTester tester, Peering peering) async {
  await tester.pumpWidget(MaterialApp(home: DevicesScreen(peering: peering)));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.pump();
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

class _ControlledPeering extends TestPeering {
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<MembershipQuery> get membership async {
    if (failRead) throw Exception('private data');
    return super.membership;
  }

  @override
  Future<void> renamePeer(PublicKey actor, String name) async {
    if (failWrite) throw Exception('private data');
    await super.renamePeer(actor, name);
  }

  @override
  Future<void> removePeer(PublicKey actor) async {
    if (failWrite) throw Exception('private data');
    await super.removePeer(actor);
  }
}

class _FakeCoordinator extends Fake implements SyncCoordinator {
  final updates = StreamController<SyncSnapshot>.broadcast();

  @override
  SyncSnapshot get snapshot =>
      SyncSnapshot(connection: SyncConnectionState.idle);

  @override
  Stream<SyncSnapshot> get changes => updates.stream;
}
