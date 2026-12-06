import 'package:flutter/material.dart';
import 'package:peering/peering.dart';

/// Edits the identity of this device.
class LocalDeviceSettingsScreen extends StatefulWidget {
  final Peering peering;
  final PeerData device;
  const LocalDeviceSettingsScreen({
    super.key,
    required this.peering,
    required this.device,
  });

  @override
  State<LocalDeviceSettingsScreen> createState() =>
      _LocalDeviceSettingsScreenState();
}

class _LocalDeviceSettingsScreenState extends State<LocalDeviceSettingsScreen> {
  late final _name = TextEditingController(text: widget.device.name);
  bool _saving = false;
  String? _inputError;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _inputError = 'Enter a device name');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.peering.renamePeer(widget.device.actor, name);
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save device. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('This device'),
        actions: [
          TextButton(
            onPressed: !_saving && _name.text != widget.device.name
                ? _save
                : null,
            child: const Text('Save'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text('Actor ID'),
          SelectableText(widget.device.actor.toString()),
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            enabled: !_saving,
            onChanged: (_) => setState(() {
              _inputError = null;
              _error = null;
            }),
            decoration: InputDecoration(
              labelText: 'Device name',
              errorText: _inputError,
            ),
          ),
          if (_error != null) Text(_error!),
        ],
      ),
    ),
  );
}
