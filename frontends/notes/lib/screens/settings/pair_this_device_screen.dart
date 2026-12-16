import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/pairing_scanner_screen.dart';
import 'package:peering/peering.dart';

/// Adds a device by scanning its QR code.
class PairThisDeviceScreen extends StatefulWidget {
  final Peering peering;
  const PairThisDeviceScreen({super.key, required this.peering});

  @override
  State<PairThisDeviceScreen> createState() => _PairThisDeviceScreenState();
}

class _PairThisDeviceScreenState extends State<PairThisDeviceScreen> {
  bool _saving = false;
  bool _scanning = false;
  PeeringState? _pendingPairing;
  bool _restartPending = false;
  String? _scanError;

  Future<void> _scan() async {
    if (_scanning || _saving) return;
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    final message = await Navigator.of(context).push<PeeringState>(
      MaterialPageRoute(builder: (context) => const PairingScannerScreen()),
    );
    if (!mounted) return;
    setState(() => _scanning = false);
    if (message == null) return;
    _pendingPairing = message;
    await _savePairing();
  }

  Future<void> _savePairing() async {
    if (_saving) return;
    final message = _pendingPairing!;
    final sync = NoteSyncProvider.maybeOf(context);
    setState(() {
      _saving = true;
      _scanError = null;
    });
    try {
      if (!_restartPending) {
        await widget.peering.mergeReplicationData(message);
        _restartPending = true;
      }
      await sync?.restartSync();
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _scanError = _restartPending
              ? 'Pairing saved. Could not restart sync.'
              : 'Could not save pairing. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Pair this device')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Scanning a QR code immediately applies its trusted devices, removals and proxy settings.',
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.qr_code_scanner),
            title: const Text('Scan QR code'),
            onTap: _saving || _scanning || _pendingPairing != null
                ? null
                : _scan,
          ),
          if (_scanError case final error?) Text(error),
          if (_pendingPairing != null && !_saving)
            TextButton(
              onPressed: _savePairing,
              child: Text(_restartPending ? 'Retry restart' : 'Retry pairing'),
            ),
        ],
      ),
    ),
  );
}
