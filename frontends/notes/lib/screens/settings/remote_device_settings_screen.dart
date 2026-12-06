import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

/// Edits a remote device. Its settings will differ from local device settings.
class RemoteDeviceSettingsScreen extends StatefulWidget {
  final Peering peering;
  final PeerData device;
  const RemoteDeviceSettingsScreen({
    super.key,
    required this.peering,
    required this.device,
  });

  @override
  State<RemoteDeviceSettingsScreen> createState() =>
      _RemoteDeviceSettingsScreenState();
}

class _RemoteDeviceSettingsScreenState
    extends State<RemoteDeviceSettingsScreen> {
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

  Future<void> _remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove device?'),
        content: const Text(
          'This action is irreversible. An existing connection remains open until it disconnects.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.peering.removePeer(widget.device.actor);
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not remove device. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Device'),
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
          Builder(
            builder: (context) {
              final coordinator = NoteSyncProvider.maybeOf(context)
                  ?.coordinator;
              return StreamBuilder<SyncSnapshot>(
                key: ObjectKey(coordinator),
                stream: coordinator?.changes,
                initialData: coordinator?.snapshot,
                builder: (context, snapshot) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Connection'),
                  subtitle: Text(
                    snapshot.data?.activePeers.contains(
                              widget.device.actor.toString(),
                            ) ==
                            true
                        ? 'Connected'
                        : 'Disconnected',
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 24),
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
          const SizedBox(height: 24),
          ListTile(
            contentPadding: EdgeInsets.zero,
            textColor: Theme.of(context).colorScheme.error,
            iconColor: Theme.of(context).colorScheme.error,
            leading: const Icon(Icons.delete_outline),
            title: const Text('Remove device'),
            onTap: _saving ? null : _remove,
          ),
        ],
      ),
    ),
  );
}
