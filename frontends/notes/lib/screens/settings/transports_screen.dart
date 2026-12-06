import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/proxy_settings_screen.dart';
import 'package:peering/peering.dart';
import 'package:sync/sync.dart';

/// Displays the configured transports and their connection status.
class TransportsScreen extends StatefulWidget {
  final Peering peering;

  const TransportsScreen({super.key, required this.peering});

  @override
  State<TransportsScreen> createState() => _TransportsScreenState();
}

class _TransportsScreenState extends State<TransportsScreen> {
  late Future<TransportQuery> _transport = widget.peering.transport;

  @override
  void didUpdateWidget(TransportsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peering != widget.peering) {
      _transport = widget.peering.transport;
    }
  }

  void _reload() {
    setState(() {
      _transport = widget.peering.transport;
    });
  }

  Future<void> _open(ProxyTransportConfig config) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) =>
            ProxySettingsScreen(peering: widget.peering, config: config),
      ),
    );
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = NoteSyncProvider.maybeOf(context)?.coordinator;
    return Scaffold(
      appBar: AppBar(title: const Text('Transports')),
      body: FutureBuilder<TransportQuery>(
        future: _transport,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const ListTile(
              title: Text('Proxy'),
              subtitle: Text('Loading…'),
            );
          }
          if (snapshot.hasError) {
            return ListTile(
              title: const Text('Proxy'),
              subtitle: const Text('Could not load transport settings.'),
              trailing: TextButton(
                onPressed: _reload,
                child: const Text('Retry'),
              ),
            );
          }
          final config = snapshot.data!.proxyConfig();
          return StreamBuilder<SyncSnapshot>(
            key: ObjectKey(coordinator),
            stream: coordinator?.changes,
            initialData: coordinator?.snapshot,
            builder: (context, sync) {
              final status = !config.isDefined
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
                      config.isDefined
                          ? '${config.url}@${config.group}'
                          : 'Not configured',
                    ),
                    trailing: Text(status),
                    onTap: () => _open(config),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
