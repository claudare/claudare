import 'dart:async';
import 'dart:convert';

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
  testWidgets('scanning an enrollment code joins the peer and proxy', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    final other = await Peering.create(MemoryPeeringStore(), peer);
    await other.changeName('Other device');
    await other.updateProxyConfig(
      ProxyTransportConfig(url: 'wss://example.test', group: 'notes'),
    );
    final message = other.getReplicationData();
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
    await _tap(tester, 'Join my devices');
    expect(find.text('Join my devices'), findsOneWidget);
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
    final proxy = peering.proxyConfig;
    expect(proxy?.url, other.proxyConfig?.url);
    expect(proxy?.group, other.proxyConfig?.group);
    expect(peering.activePeers.map((peer) => peer.publicKey), [peer]);
    expect(find.text(other.name), findsOneWidget);
    expect(restarts, 1);
    expect(find.text('Devices'), findsWidgets);
  });

  testWidgets('a removed device shows its status without enrollment actions', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final other = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(42),
    );
    await other.removePeer(peering.key);
    await peering.mergeReplicationData(other.getReplicationData());
    await _show(tester, peering);
    expect(find.text('This device was removed.'), findsOneWidget);
    expect(find.text('Join my devices'), findsNothing);
    expect(find.text('Enroll another device'), findsNothing);
  });

  testWidgets('shows device tiles and enrollment and join actions', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.mergeReplicationData(
      (await Peering.create(MemoryPeeringStore(), peer)).getReplicationData(),
    );
    await _show(tester, peering);

    expect(find.text('Enroll another device'), findsOneWidget);
    expect(find.text('Join my devices'), findsOneWidget);
    expect(find.text('Test device'), findsOneWidget);
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text(peer.toString()), findsOneWidget);
  });

  testWidgets('cancelling the scanner leaves joining available', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _tap(tester, 'Join my devices');
    await tester.tap(find.text('Scan QR code'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Scan QR code'))
          .onTap,
      isNotNull,
    );
    expect(peering.activePeers.map((peer) => peer.publicKey), isEmpty);
    expect(peering.proxyConfig, isNull);
  });

  testWidgets('copies the contents of the enrollment QR code', (tester) async {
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
    await _tap(tester, 'Enroll another device');
    expect(find.text('Enroll another device'), findsOneWidget);
    expect(find.text('Copy enrollment code'), findsOneWidget);
    expect(find.text(peering.key.toString()), findsNothing);
    final qr = tester.widget<BarcodeView>(find.byType(BarcodeView));
    await _tap(tester, 'Copy enrollment code');
    expect(find.text('Enrollment code copied'), findsOneWidget);
    expect(utf8.encode(copied!), qr.bytes);
  });

  testWidgets('applying an enrollment code joins the peer and restarts sync', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final other = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(42),
    );
    await other.changeName('Téléphone');
    var restarts = 0;
    await tester.pumpWidget(
      NoteSyncProvider(
        restartSync: () async => restarts++,
        child: MaterialApp(home: DevicesScreen(peering: peering)),
      ),
    );
    await _tap(tester, 'Join my devices');
    expect(find.text('Enrollment code'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField),
      utf8.decode(other.getReplicationData().toBytes()),
    );
    await _tap(tester, 'Apply code');
    expect(find.text('Téléphone'), findsOneWidget);
    expect(restarts, 1);
  });

  testWidgets('invalid enrollment code leaves membership unchanged', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _tap(tester, 'Join my devices');
    await tester.enterText(find.byType(TextField), 'invalid');
    await _tap(tester, 'Apply code');
    expect(find.text('Enter a valid enrollment code.'), findsOneWidget);
    expect(peering.activePeers, isEmpty);
  });

  testWidgets('shows an enrollment code without a configured proxy', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await _tap(tester, 'Enroll another device');

    final qr = tester.widget<BarcodeView>(find.byType(BarcodeView));
    final other = await Peering.create(
      MemoryPeeringStore(),
      PublicKey.staticValue(42),
    );
    await other.mergeReplicationData(PeeringState.fromBytes(qr.bytes!));
    expect(other.activePeers.single.publicKey, peering.key);
    expect(other.activePeers.single.name, 'Test device');
    expect(other.proxyConfig, isNull);
  });

  testWidgets('sizes the enrollment QR code to the available width', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(368, 700));
    await _show(tester, peering);
    await _tap(tester, 'Enroll another device');
    final qr = find.byType(BarcodeView);
    expect(tester.getSize(qr), const Size.square(320));

    await tester.binding.setSurfaceSize(const Size(800, 700));
    await tester.pumpAndSettle();
    expect(tester.getSize(qr), const Size.square(360));
  });

  testWidgets('updates peer status as sessions change', (tester) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.mergeReplicationData(
      (await Peering.create(MemoryPeeringStore(), peer)).getReplicationData(),
    );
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

  testWidgets('renames local device', (tester) async {
    final peering = await TestPeering().ready();
    await _show(tester, peering);
    await tester.tap(find.byKey(ValueKey(peering.key)));
    await tester.pumpAndSettle();
    expect(find.text('Actor ID'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Save'))
          .onPressed,
      isNull,
    );
    await tester.enterText(find.widgetWithText(TextField, 'Device name'), '  ');
    await _tap(tester, 'Save');
    expect(find.text('Enter a device name'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Device name'),
      'Renamed',
    );
    await _tap(tester, 'Save');
    expect(find.text('Renamed'), findsOneWidget);
    expect(peering.name, 'Renamed');
  });

  testWidgets('removal requires confirmation and refreshes devices', (
    tester,
  ) async {
    final peering = await TestPeering().ready();
    final peer = PublicKey.staticValue(42);
    await peering.mergeReplicationData(
      (await Peering.create(MemoryPeeringStore(), peer)).getReplicationData(),
    );
    await _show(tester, peering);
    await tester.tap(find.byKey(ValueKey(peer)));
    await tester.pumpAndSettle();
    await _tap(tester, 'Remove device');
    expect(find.textContaining('irreversible'), findsOneWidget);
    await _tap(tester, 'Cancel');
    expect(peering.activePeers.map((peer) => peer.publicKey), [peer]);
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect(peering.activePeers.map((peer) => peer.publicKey), isEmpty);
    expect(find.text(peer.toString()), findsNothing);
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
    expect(peering.name, 'New name');
  });

  testWidgets('removal failure keeps device and permits retry', (tester) async {
    final peering = _ControlledPeering();
    await peering.ready();
    final peer = PublicKey.staticValue(42);
    await peering.mergeReplicationData(
      (await Peering.create(MemoryPeeringStore(), peer)).getReplicationData(),
    );
    await _show(tester, peering);
    await tester.tap(find.byKey(ValueKey(peer)));
    await tester.pumpAndSettle();
    peering.failWrite = true;
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect(find.text('Could not remove device. Try again.'), findsOneWidget);
    expect(peering.activePeers.map((peer) => peer.publicKey), [peer]);
    peering.failWrite = false;
    await _tap(tester, 'Remove device');
    await _tap(tester, 'Remove');
    expect(peering.activePeers.map((peer) => peer.publicKey), isEmpty);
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
  bool failWrite = false;

  @override
  Future<void> changeName(String name) async {
    if (failWrite) throw Exception('private data');
    await super.changeName(name);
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
