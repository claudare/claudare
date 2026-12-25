import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/rendering.dart';
import 'package:peering/peering.dart';

/// Shows this device's enrollment QR code and copies its contents.
class EnrollAnotherDeviceScreen extends StatelessWidget {
  final PeeringState message;

  const EnrollAnotherDeviceScreen({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final bytes = PeeringStateBinaryCodec().toBinary(message);
    return Scaffold(
      appBar: AppBar(title: const Text('Enroll another device')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          LayoutBuilder(
            builder: (context, constraints) => Center(
              child: BarcodeView.bytes(
                bytes,
                width: min(360, constraints.maxWidth),
                semanticLabel: 'Device enrollment QR code',
                errorBuilder: (context, error) =>
                    const Text('Could not create an enrollment QR code.'),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () async {
              try {
                await Clipboard.setData(
                  ClipboardData(text: message.toBase64()),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Enrollment code copied')),
                );
              } on Exception {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Could not copy enrollment code. Try again.'),
                  ),
                );
              }
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy enrollment code'),
          ),
        ],
      ),
    );
  }
}
