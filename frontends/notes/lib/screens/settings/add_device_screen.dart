import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:peering/peering.dart';

/// Adds a device by its public key.
class AddDeviceScreen extends StatefulWidget {
  final Peering peering;
  const AddDeviceScreen({super.key, required this.peering});

  @override
  State<AddDeviceScreen> createState() => _AddDeviceScreenState();
}

class _AddDeviceScreenState extends State<AddDeviceScreen> {
  final _key = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (_saving) return;
    late PublicKey actor;
    try {
      actor = PublicKey.fromString(_key.text.trim());
    } on FormatException {
      setState(() => _error = 'Enter a valid public key');
      return;
    } on ArgumentError {
      setState(() => _error = 'Enter a valid public key');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final membership = await widget.peering.membership;
      if (membership.getPeer(actor) != null) {
        if (mounted) {
          setState(() {
            _saving = false;
            _error = 'Peer already exists';
          });
        }
        return;
      }
      await widget.peering.acceptPeer(actor);
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not add device. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Pair to another device')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          TextField(
            controller: _key,
            enabled: !_saving,
            onChanged: (_) => setState(() => _error = null),
            decoration: InputDecoration(
              labelText: 'Public key',
              errorText: _error,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _add,
            child: const Text('Add'),
          ),
        ],
      ),
    ),
  );
}
