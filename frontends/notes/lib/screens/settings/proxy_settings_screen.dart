import 'package:flutter/material.dart';
import 'package:peering/peering.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/server_url_presets.dart';
import 'package:notes/screens/settings/transport_health_check.dart';
import 'package:sync/sync.dart';

/// Edits saved transport settings and checks server availability.
class ProxySettingsScreen extends StatefulWidget {
  final Peering peering;
  final ProxyTransportConfig config;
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
  late final _url = TextEditingController(text: widget.config.url);
  late final _group = TextEditingController(text: widget.config.group);
  late bool _enabled = widget.config.isDefined;
  bool _saving = false;
  bool _testing = false;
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

  bool get _groupSet => _group.text.trim().isNotEmpty;
  bool get _configured => _serverUri != null && _groupSet;

  void _inputChanged(String _) {
    setState(() {
      _revision++;
      _testResult = null;
      _saveError = null;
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
          ? ProxyTransportConfig.undefined()
          : ProxyTransportConfig(url: _url.text.trim(), group: _group.text);
      await widget.peering.updateProxyTransport(config);
      if (!mounted) return;
      setState(() {
        _enabled = config.isDefined;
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
    try {
      await sync.restartSync();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError =
              'Settings saved, but replication could not be restarted. '
              'Try again.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _saving = false);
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
      appBar: AppBar(title: const Text('Proxy Settings')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (_enabled)
            TextButton(
              onPressed: _saving || _testing
                  ? null
                  : () => _save(disable: true),
              child: const Text('Disable proxy transport'),
            ),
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
              errorText: _validate && !_groupSet ? 'Enter a group' : null,
            ),
          ),
          if (_saveError != null) Text(_saveError!),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving || _testing ? null : _save,
            child: Text(_saving ? 'Saving…' : 'Save'),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: !_saving && !_testing && _configured
                ? _testConnection
                : null,
            style: _testResult == null
                ? null
                : OutlinedButton.styleFrom(
                    foregroundColor: _testResult! ? Colors.green : Colors.red,
                    side: BorderSide(
                      color: _testResult! ? Colors.green : Colors.red,
                    ),
                  ),
            child: Text(_testing ? 'Testing…' : 'Test connection'),
          ),
          if (_testResult != null)
            Text(_testResult! ? 'Connection successful' : 'Connection failed'),
          const SizedBox(height: 24),
          Builder(
            builder: (context) {
              final coordinator = NoteSyncProvider.maybeOf(context)
                  ?.coordinator;
              return StreamBuilder<SyncSnapshot>(
                key: ObjectKey(coordinator),
                stream: coordinator?.changes,
                initialData: coordinator?.snapshot,
                builder: (context, snapshot) {
                  final failure = snapshot.data;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Latest failure'),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(failure?.lastFailure ?? 'None'),
                        if (failure?.lastFailureAt != null)
                          Text(
                            failure!.lastFailureAt!
                                .toLocal()
                                .toString()
                                .split('.')
                                .first,
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ],
      ),
    ),
  );
}
