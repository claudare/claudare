import 'package:flutter/material.dart';
import 'package:peering/peering.dart';
import 'package:transport_proxy/transport_proxy.dart';
import 'package:notes/screens/server_url_presets.dart';

/// Enables or skips server configuration without opening a connection.
class SyncSetup extends StatefulWidget {
  final Peering peering;
  final VoidCallback onSaved;
  final String initialServerUrl;
  final String initialGroup;

  const SyncSetup({
    super.key,
    required this.peering,
    required this.onSaved,
    this.initialServerUrl = 'ws://localhost:7000',
    this.initialGroup = '0',
  });

  @override
  State<SyncSetup> createState() => _SyncSetupState();
}

class _SyncSetupState extends State<SyncSetup> {
  late final _url = TextEditingController(text: widget.initialServerUrl);
  late final _group = TextEditingController(text: widget.initialGroup);
  String? _inputError;
  String? _groupError;
  String? _saveError;
  bool _saving = false;

  @override
  void dispose() {
    _url.dispose();
    _group.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final value = _url.text.trim();
    final group = _group.text;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty) {
      setState(() => _inputError = 'Enter a ws or wss URL with a host');
      return;
    }
    if (!ProxyTransportConfig.isValidGroup(group)) {
      setState(() {
        _inputError = null;
        _groupError = 'Use ASCII letters and digits only';
      });
      return;
    }
    await _persist(ProxyTransportConfig(url: value, group: group));
  }

  Future<void> _skip() => _persist(null);

  Future<void> _persist(ProxyTransportConfig? config) async {
    if (_saving) return;
    setState(() {
      _inputError = null;
      _saveError = null;
      _groupError = null;
      _saving = true;
    });
    try {
      await widget.peering.updateProxyConfig(config);
      if (mounted) widget.onSaved();
    } on Exception {
      if (mounted) {
        setState(() {
          _saveError = 'Could not save sync settings. Try again.';
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Sync setup')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        TextField(
          controller: _url,
          enabled: !_saving,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: 'Replication server URL',
            errorText: _inputError,
          ),
        ),
        ServerUrlPresets(
          enabled: !_saving,
          onSelected: (url) => setState(() {
            _url.text = url;
            _inputError = null;
          }),
        ),
        TextField(
          controller: _group,
          enabled: !_saving,
          decoration: InputDecoration(
            labelText: 'Group',
            errorText: _groupError,
          ),
        ),
        if (_saveError != null) Text(_saveError!),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Continue'),
        ),
        TextButton(
          onPressed: _saving ? null : _skip,
          child: const Text('Skip'),
        ),
      ],
    ),
  );
}
