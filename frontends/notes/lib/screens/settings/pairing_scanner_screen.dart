import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:peering/peering.dart';

/// Reads a pairing QR code from the camera.
class PairingScannerScreen extends StatefulWidget {
  const PairingScannerScreen({super.key});

  @override
  State<PairingScannerScreen> createState() => _PairingScannerScreenState();
}

class _PairingScannerScreenState extends State<PairingScannerScreen> {
  final _scanner = ScannerController(formats: {BarcodeFormat.qrCode});
  bool _finished = false;
  bool _invalid = false;

  void _detect(BarcodeCapture capture) {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final PairingMessage message;
    try {
      message = PairingMessage.fromBytes(capture.barcode.bytes);
      if (message.relay case final relay?) {
        ProxyTransportConfig(url: relay.url, group: relay.group);
      }
    } catch (_) {
      // catching all errors for now
      setState(() => _invalid = true);
      return;
    }
    _finished = true;
    Navigator.of(context).pop(message);
  }

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan QR code')),
    body: Column(
      children: [
        Expanded(
          child: BarcodeScanner(controller: _scanner, onDetect: _detect),
        ),
        if (_invalid)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Scan a valid device pairing QR code.'),
          ),
      ],
    ),
  );
}
