import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:claudare_crypto/crypto.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/device_settings_screen.dart';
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
                    : () => _open(_ShareKeyScreen(actor: own.actor)),
              ),
              ListTile(
                leading: const Icon(Icons.add_link),
                title: const Text('Pair to another device'),
                trailing: const Icon(Icons.chevron_right),
                onTap: membership == null
                    ? null
                    : () => _open(_AddDeviceScreen(peering: widget.peering)),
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
                        _deviceCard(
                          own,
                          'this device',
                          () => _open(
                            LocalDeviceSettingsScreen(
                              peering: widget.peering,
                              device: own,
                            ),
                          ),
                        ),
                        for (final actor in membership!.activePeers())
                          if (membership.getPeer(actor) case final peer?)
                            _deviceCard(
                              peer,
                              active.contains(actor.toString())
                                  ? 'connected'
                                  : 'disconnected',
                              () => _open(
                                RemoteDeviceSettingsScreen(
                                  peering: widget.peering,
                                  device: peer,
                                ),
                              ),
                            ),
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

  Widget _deviceCard(PeerData device, String status, VoidCallback onTap) =>
      Card(
        child: ListTile(
          key: ValueKey(device.actor),
          title: Text(device.name.isEmpty ? 'Unnamed device' : device.name),
          subtitle: Text(device.actor.toString()),
          trailing: Text(status),
          titleAlignment: ListTileTitleAlignment.top,
          isThreeLine: true,
          onTap: onTap,
        ),
      );
}

class _ShareKeyScreen extends StatelessWidget {
  final PublicKey actor;
  const _ShareKeyScreen({required this.actor});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair another device')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text('Public key'),
        SelectableText(actor.toString()),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: actor.toString()));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Public key copied')),
              );
            } on Exception {
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Could not copy public key. Try again.'),
                ),
              );
            }
          },
          icon: const Icon(Icons.copy),
          label: const Text('Copy'),
        ),
      ],
    ),
  );
}

class _AddDeviceScreen extends StatefulWidget {
  final Peering peering;
  const _AddDeviceScreen({required this.peering});

  @override
  State<_AddDeviceScreen> createState() => _AddDeviceScreenState();
}

class _AddDeviceScreenState extends State<_AddDeviceScreen> {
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
