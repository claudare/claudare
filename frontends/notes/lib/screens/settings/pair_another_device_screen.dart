import 'dart:math';

import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/rendering.dart';
import 'package:peering/peering.dart';

/// Shows this device's pairing QR code and public key.
class PairAnotherDeviceScreen extends StatelessWidget {
  final PublicKey actor;
  final String name;
  final Future<TransportQuery> transport;

  const PairAnotherDeviceScreen({
    super.key,
    required this.actor,
    required this.name,
    required this.transport,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair another device')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        FutureBuilder<TransportQuery>(
          future: transport,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return const Text('Could not load proxy settings.');
            }
            final config = snapshot.data!.proxyConfig();
            final message = PairingMessage(
              initiator: actor,
              name: name,
              relay: config == null
                  ? null
                  : PairingRelayConfig(url: config.url, group: config.group),
            );
            return LayoutBuilder(
              builder: (context, constraints) => Center(
                child: BarcodeView.bytes(
                  message.toBytes(),
                  width: min(360, constraints.maxWidth),
                  semanticLabel: 'Device pairing QR code',
                  errorBuilder: (context, error) =>
                      const Text('Could not create a pairing QR code.'),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 16),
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
