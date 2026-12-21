import 'package:flutter/material.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:peering/peering.dart';

/// Reads an enrollment QR code from the camera.
class EnrollmentQrScannerScreen extends StatefulWidget {
  const EnrollmentQrScannerScreen({super.key});

  @override
  State<EnrollmentQrScannerScreen> createState() =>
      _EnrollmentQrScannerScreenState();
}

class _EnrollmentQrScannerScreenState extends State<EnrollmentQrScannerScreen> {
  final _scanner = ScannerController(formats: {BarcodeFormat.qrCode});
  final _codec = PeeringStateBinaryCodec();
  bool _finished = false;
  bool _invalid = false;

  void _detect(BarcodeCapture capture) {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final PeeringState message;
    try {
      message = _codec.fromBinary(capture.barcode.bytes);
    } on FormatException {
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
            child: Text('Scan a valid device enrollment QR code.'),
          ),
      ],
    ),
  );
}
