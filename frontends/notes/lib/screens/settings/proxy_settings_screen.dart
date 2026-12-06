import 'package:flutter/material.dart';
import 'package:peering/peering.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/server_url_presets.dart';
import 'package:notes/screens/settings/transport_health_check.dart';
import 'package:sync/sync.dart';

/// Edits saved transport settings and checks server availability.
class ProxySettingsScreen extends StatefulWidget {
  final Peering peering;
  final ProxyTransportConfig? config;
  final Future<bool> Function(Uri) testConnection;

  ProxySettingsScreen({
    super.key,
    required this.peering,
    required this.config,
    Future<bool> Function(Uri)? testConnection,
  }) : testConnection = testConnection ?? TransportHealthCheck().call;

  @override
  State<ProxySettingsScreen> createState() => _ProxySettingsScreenState();
}

class _ProxySettingsScreenState extends State<ProxySettingsScreen> {
  late final _url = TextEditingController(text: widget.config?.url ?? '');
  late final _group = TextEditingController(text: widget.config?.group ?? '');
  late bool _enabled = widget.config != null;
  late String _savedUrl = widget.config?.url ?? '';
  late String _savedGroup = widget.config?.group ?? '';
  bool _saving = false;
  bool _testing = false;
  bool _restartFailed = false;
  bool _validate = false;
  bool? _testResult;
  String? _saveError;
  int _revision = 0;

  Uri? get _serverUri {
    final uri = Uri.tryParse(_url.text.trim());
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty) {
      return null;
    }
    return uri;
  }

  bool get _groupSet => ProxyTransportConfig.isValidGroup(_group.text);
  bool get _configured => _serverUri != null && _groupSet;
  bool get _changed =>
      _url.text.trim() != _savedUrl || _group.text != _savedGroup;

  void _inputChanged(String _) {
    setState(() {
      _revision++;
      _testResult = null;
      if (!_restartFailed) _saveError = null;
    });
  }

  Future<void> _save({bool disable = false}) async {
    if (_saving || _testing) return;
    final sync = NoteSyncProvider.of(context);
    if (!disable && !_configured) {
      setState(() => _validate = true);
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final config = disable
          ? null
          : ProxyTransportConfig(url: _url.text.trim(), group: _group.text);
      await widget.peering.updateProxyTransport(config);
      if (!mounted) return;
      setState(() {
        _enabled = config != null;
        _savedUrl = config?.url ?? '';
        _savedGroup = config?.group ?? '';
        if (disable) {
          _url.clear();
          _group.clear();
          _validate = false;
          _testResult = null;
        }
      });
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = 'Could not save transport settings. Try again.';
        });
      }
      return;
    }
    await _restart(sync);
  }

  Future<void> _retryRestart() async {
    if (_saving || _testing) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    await _restart(NoteSyncProvider.of(context));
  }

  Future<void> _restart(NoteSyncProvider sync) async {
    try {
      await sync.restartSync();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _restartFailed = true;
          _saveError =
              'Settings saved, but replication could not be restarted. '
              'Try again.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _restartFailed = false;
      _saveError = null;
    });
  }

  Future<void> _testConnection() async {
    if (_saving || _testing || !_configured) return;
    final revision = _revision;
    final uri = _serverUri!;
    final healthUrl = Uri(
      scheme: uri.scheme == 'ws' ? 'http' : 'https',
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/health',
    );
    setState(() {
      _testing = true;
      _testResult = null;
    });
    bool result;
    try {
      result = await widget.testConnection(healthUrl);
    } on Exception {
      result = false;
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      if (revision == _revision) _testResult = result;
    });
  }

  Future<void> _confirmDisable() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disable proxy transport?'),
        content: const Text(
          'Disabling the transport may disable it on other devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Disable'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _save(disable: true);
  }

  @override
  void dispose() {
    _url.dispose();
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Proxy Settings'),
        actions: [
          TextButton(
            onPressed: _saving || _testing || !_changed ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Builder(
            builder: (context) {
              final runtime = NoteSyncProvider.maybeOf(context);
              final coordinator = runtime?.coordinator;
              return StreamBuilder<SyncSnapshot>(
                key: ObjectKey(coordinator),
                stream: coordinator?.changes,
                initialData: coordinator?.snapshot,
                builder: (context, snapshot) {
                  final data = snapshot.data;
                  final status = !_enabled
                      ? 'Disabled'
                      : switch (data?.connection) {
                          SyncConnectionState.idle => 'Idle',
                          SyncConnectionState.connecting => 'Connecting',
                          SyncConnectionState.connected => 'Connected',
                          SyncConnectionState.reconnecting => 'Reconnecting',
                          SyncConnectionState.closed => 'Closed',
                          null => 'Disconnected',
                        };
                  return Column(
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Connection'),
                        subtitle: Text(status),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Latest failure'),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(data?.lastFailure ?? 'None'),
                            if (data?.lastFailureAt != null)
                              Text(
                                data!.lastFailureAt!
                                    .toLocal()
                                    .toString()
                                    .split('.')
                                    .first,
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _url,
            enabled: !_saving,
            keyboardType: TextInputType.url,
            onChanged: _inputChanged,
            decoration: InputDecoration(
              labelText: 'Server URL',
              errorText: _validate && _serverUri == null
                  ? 'Enter a ws or wss URL with a host'
                  : null,
            ),
          ),
          ServerUrlPresets(
            enabled: !_saving,
            onSelected: (url) {
              _url.text = url;
              _inputChanged(url);
            },
          ),
          TextField(
            controller: _group,
            enabled: !_saving,
            onChanged: _inputChanged,
            decoration: InputDecoration(
              labelText: 'Group',
              errorText: _validate && !_groupSet
                  ? 'Use ASCII letters and digits only'
                  : null,
            ),
          ),
          if (_saveError != null) Text(_saveError!),
          if (_restartFailed)
            TextButton(
              onPressed: _saving || _testing ? null : _retryRestart,
              child: const Text('Retry restart'),
            ),
          const SizedBox(height: 12),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.network_check),
            title: Text(_testing ? 'Testing…' : 'Test connection'),
            subtitle: _testResult == null
                ? null
                : Text(
                    _testResult!
                        ? 'Connection successful'
                        : 'Connection failed',
                  ),
            onTap: !_saving && !_testing && _configured
                ? _testConnection
                : null,
          ),
          if (_enabled) ...[
            const SizedBox(height: 24),
            ListTile(
              contentPadding: EdgeInsets.zero,
              textColor: Theme.of(context).colorScheme.error,
              iconColor: Theme.of(context).colorScheme.error,
              leading: const Icon(Icons.link_off),
              title: const Text('Disable Transport'),
              onTap: _saving || _testing ? null : _confirmDisable,
            ),
          ],
        ],
      ),
    ),
  );
}
