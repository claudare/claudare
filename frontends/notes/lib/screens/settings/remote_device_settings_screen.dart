import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

/// Shows a paired device and allows removal.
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
  bool _saving = false;
  String? _error;

  Future<void> _remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove device?'),
        content: const Text('This action is irreversible.'),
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
      final sync = NoteSyncProvider.maybeOf(context);
      await widget.peering.removePeer(widget.device.publicKey);
      await sync?.restartSync();
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _error =
              widget.peering.getPeerStatus(widget.device.publicKey) ==
                  PeerStatus.removed
              ? 'Device removed. Could not restart sync. Try again.'
              : 'Could not remove device. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Device')),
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
                              widget.device.publicKey.toString(),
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
          SelectableText(widget.device.publicKey.toString()),
          const SizedBox(height: 16),
          Text(widget.device.name),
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
