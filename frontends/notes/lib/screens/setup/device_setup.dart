import 'package:flutter/material.dart';
import 'package:peering/peering.dart';

/// Registers this device with its chosen name.
class DeviceSetup extends StatefulWidget {
  final Peering peering;
  final VoidCallback onSaved;

  const DeviceSetup({super.key, required this.peering, required this.onSaved});

  @override
  State<DeviceSetup> createState() => _DeviceSetupState();
}

class _DeviceSetupState extends State<DeviceSetup> {
  final _name = TextEditingController();
  String? _inputError;
  String? _saveError;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _inputError = 'Enter a device name');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await widget.peering.selfRegister(name);
      if (mounted) widget.onSaved();
    } on Exception {
      if (mounted) {
        setState(() {
          _saveError = 'Could not register device. Try again.';
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Device setup')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        TextField(
          controller: _name,
          enabled: !_saving,
          decoration: InputDecoration(
            labelText: 'Device name',
            errorText: _inputError,
          ),
        ),
        if (_saveError != null) Text(_saveError!),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Continue'),
        ),
      ],
    ),
  );
}
