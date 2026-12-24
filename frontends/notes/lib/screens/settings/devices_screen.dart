import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/enroll_another_device_screen.dart';
import 'package:notes/screens/settings/join_my_devices_screen.dart';
import 'package:notes/screens/settings/local_device_settings_screen.dart';
import 'package:notes/screens/settings/remote_device_settings_screen.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

/// Displays this device, enrolled devices, and enrollment actions.
class DevicesScreen extends StatefulWidget {
  final Peering peering;

  const DevicesScreen({super.key, required this.peering});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  Future<void> _open(Widget screen) async {
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (context) => screen));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: widget.peering.changes,
    builder: (context, _) => _buildDevices(context),
  );

  Widget _buildDevices(BuildContext context) {
    final coordinator = NoteSyncProvider.maybeOf(context)?.coordinator;
    final membership = widget.peering;
    final own = PeerData(
      publicKey: membership.ownPublicKey,
      name: membership.name,
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: membership.isRemoved
          ? const ListTile(
              title: Text('This device was removed.'),
              subtitle: Text(
                'Sync is disabled. Your local notes are still available.',
              ),
            )
          : ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.qr_code),
                  title: const Text('Enroll another device'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _open(
                    EnrollAnotherDeviceScreen(
                      message: membership.getReplicationData(),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.add_link),
                  title: const Text('Join my devices'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      _open(JoinMyDevicesScreen(peering: widget.peering)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                  child: Text(
                    'Devices',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                StreamBuilder<PeerConnectionsSnapshot>(
                  key: ObjectKey(coordinator),
                  stream: coordinator?.changes,
                  initialData: coordinator?.snapshot,
                  builder: (context, sync) {
                    final active = sync.data?.activePeers ?? const <String>[];
                    return Column(
                      children: [
                        _deviceTile(
                          own,
                          'This device',
                          () => _open(
                            LocalDeviceSettingsScreen(
                              peering: widget.peering,
                              device: own,
                            ),
                          ),
                        ),
                        for (final peer in membership.activePeers) ...[
                          const Divider(height: 1),
                          _deviceTile(
                            peer,
                            active.contains(peer.publicKey.toString())
                                ? 'Connected'
                                : 'Disconnected',
                            () => _open(
                              RemoteDeviceSettingsScreen(
                                peering: widget.peering,
                                device: peer,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ],
            ),
    );
  }

  Widget _deviceTile(PeerData device, String status, VoidCallback onTap) =>
      ListTile(
        key: ValueKey(device.publicKey),
        title: Text(device.name.isEmpty ? 'Unnamed device' : device.name),
        subtitle: Text(
          device.publicKey.toString(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [Text(status), const Icon(Icons.chevron_right)],
        ),
        onTap: onTap,
      );
}
