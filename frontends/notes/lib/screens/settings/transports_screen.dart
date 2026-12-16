import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/proxy_settings_screen.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';
import 'package:transport_proxy/transport_proxy.dart';

/// Displays the configured transports and their connection status.
class TransportsScreen extends StatefulWidget {
  final Peering peering;

  const TransportsScreen({super.key, required this.peering});

  @override
  State<TransportsScreen> createState() => _TransportsScreenState();
}

class _TransportsScreenState extends State<TransportsScreen> {
  Future<void> _open(ProxyTransportConfig? config) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            ProxySettingsScreen(peering: widget.peering, config: config),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: widget.peering.changes,
    builder: (context, _) => _buildTransports(context),
  );

  Widget _buildTransports(BuildContext context) {
    final coordinator = NoteSyncProvider.maybeOf(context)?.coordinator;
    final config = widget.peering.proxyConfig;
    return Scaffold(
      appBar: AppBar(title: const Text('Transports')),
      body: StreamBuilder<SyncSnapshot>(
        key: ObjectKey(coordinator),
        stream: coordinator?.changes,
        initialData: coordinator?.snapshot,
        builder: (context, sync) {
          final status = config == null
              ? 'Disabled'
              : switch (sync.data?.connection) {
                  SyncConnectionState.connected => 'Connected',
                  SyncConnectionState.connecting => 'Connecting',
                  SyncConnectionState.reconnecting => 'Error',
                  _ => 'Disconnected',
                };
          return ListView(
            children: [
              ListTile(
                title: const Text('Proxy'),
                subtitle: Text(
                  config != null
                      ? '${config.url}@${config.group}'
                      : 'Not configured',
                ),
                trailing: Text(status),
                onTap: widget.peering.isRemoved ? null : () => _open(config),
              ),
            ],
          );
        },
      ),
    );
  }
}
