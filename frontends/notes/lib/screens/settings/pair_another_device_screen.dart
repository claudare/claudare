import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/rendering.dart';
import 'package:peering/peering.dart';

/// Shows this device's pairing QR code and public key.
class PairAnotherDeviceScreen extends StatelessWidget {
  final PairingMessage message;

  const PairAnotherDeviceScreen({super.key, required this.message});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair another device')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        LayoutBuilder(
          builder: (context, constraints) => Center(
            child: BarcodeView.bytes(
              message.toBytes(),
              width: min(360, constraints.maxWidth),
              semanticLabel: 'Device pairing QR code',
              errorBuilder: (context, error) =>
                  const Text('Could not create a pairing QR code.'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text('Public key'),
        SelectableText(message.initiator.toString()),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () async {
            try {
              await Clipboard.setData(
                ClipboardData(text: message.initiator.toString()),
              );
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Public key copied')),
              );
            } on Exception {
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Could not copy public key. Try again.'),
                ),
              );
            }
          },
          icon: const Icon(Icons.copy),
          label: const Text('Copy'),
        ),
      ],
    ),
  );
}
