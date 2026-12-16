import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/enrollment_qr_scanner_screen.dart';
import 'package:peering/peering.dart';

/// Joins this device to others using an enrollment QR code or code.
class JoinMyDevicesScreen extends StatefulWidget {
  final Peering peering;
  const JoinMyDevicesScreen({super.key, required this.peering});

  @override
  State<JoinMyDevicesScreen> createState() => _JoinMyDevicesScreenState();
}

class _JoinMyDevicesScreenState extends State<JoinMyDevicesScreen> {
  final _code = TextEditingController();
  bool _saving = false;
  bool _scanning = false;
  PeeringState? _pendingPairing;
  bool _restartPending = false;
  String? _error;

  bool get _busy => _saving || _scanning || _pendingPairing != null;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    if (_busy) return;
    try {
      _pendingPairing = PeeringState.fromBytes(utf8.encode(_code.text.trim()));
    } on FormatException {
      setState(() => _error = 'Enter a valid enrollment code.');
      return;
    }
    await _savePairing();
  }

  Future<void> _scan() async {
    if (_busy) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    final message = await Navigator.of(context).push<PeeringState>(
      MaterialPageRoute(
        builder: (context) => const EnrollmentQrScannerScreen(),
      ),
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
      _error = null;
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
          _error = _restartPending
              ? 'Devices joined, but sync could not be restarted.'
              : 'Could not join your devices. Try again.';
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
      appBar: AppBar(title: const Text('Join my devices')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text(
            'Only use enrollment codes you trust. '
            'Joining immediately applies shared devices, removals and '
            'proxy settings.',
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.qr_code_scanner),
            title: const Text('Scan QR code'),
            onTap: _busy ? null : _scan,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _code,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 2,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Enrollment code',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy ? null : _apply,
            child: const Text('Apply code'),
          ),
          if (_error case final error?) Text(error),
          if (_pendingPairing != null && !_saving)
            TextButton(
              onPressed: _savePairing,
              child: Text(_restartPending ? 'Retry restart' : 'Retry joining'),
            ),
        ],
      ),
    ),
  );
}
