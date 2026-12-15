import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/pair_this_device_screen.dart';
import 'package:notes/screens/settings/pair_another_device_screen.dart';
import 'package:notes/screens/settings/local_device_settings_screen.dart';
import 'package:notes/screens/settings/remote_device_settings_screen.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

/// Displays this device, paired devices, and pairing actions.
class DevicesScreen extends StatefulWidget {
  final Peering peering;

  const DevicesScreen({super.key, required this.peering});

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late Future<MembershipQuery> _membership = widget.peering.membership;

  void _reload() {
    setState(() {
      _membership = widget.peering.membership;
    });
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (context) => screen));
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = NoteSyncProvider.maybeOf(context)?.coordinator;
    return Scaffold(
      appBar: AppBar(title: const Text('Devices')),
      body: FutureBuilder<MembershipQuery>(
        future: _membership,
        builder: (context, snapshot) {
          final membership = snapshot.data;
          final own = membership?.ownPeer();
          return ListView(
            children: [
              ListTile(
                leading: const Icon(Icons.qr_code),
                title: const Text('Pair another device'),
                trailing: const Icon(Icons.chevron_right),
                onTap: own == null
                    ? null
                    : () => _open(
                        PairAnotherDeviceScreen(
                          actor: own.actor,
                          name: own.name,
                          transport: widget.peering.transport,
                        ),
                      ),
              ),
              ListTile(
                leading: const Icon(Icons.add_link),
                title: const Text('Pair this device'),
                trailing: const Icon(Icons.chevron_right),
                onTap: membership == null
                    ? null
                    : () =>
                          _open(PairThisDeviceScreen(peering: widget.peering)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                child: Text(
                  'Devices',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (snapshot.connectionState != ConnectionState.done)
                const ListTile(title: Text('Loading…'))
              else if (snapshot.hasError || own == null)
                ListTile(
                  title: const Text('Could not load devices. Try again.'),
                  trailing: TextButton(
                    onPressed: _reload,
                    child: const Text('Retry'),
                  ),
                )
              else
                StreamBuilder<SyncSnapshot>(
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
                        for (final actor in membership!.activePeers())
                          if (membership.getPeer(actor) case final peer?) ...[
                            const Divider(height: 1),
                            _deviceTile(
                              peer,
                              active.contains(actor.toString())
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
          );
        },
      ),
    );
  }

  Widget _deviceTile(PeerData device, String status, VoidCallback onTap) =>
      ListTile(
        key: ValueKey(device.actor),
        title: Text(device.name.isEmpty ? 'Unnamed device' : device.name),
        subtitle: Text(
          device.actor.toString(),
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
