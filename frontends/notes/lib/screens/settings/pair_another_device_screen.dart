import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shows this device's public key for pairing.
class PairAnotherDeviceScreen extends StatelessWidget {
  final PublicKey actor;
  const PairAnotherDeviceScreen({super.key, required this.actor});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair another device')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('Public key'),
        SelectableText(actor.toString()),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: actor.toString()));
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
