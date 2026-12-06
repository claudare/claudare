import 'dart:async';

import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:peering/peering.dart';

/// Adds and removes saved peer identities without editing existing peers.
class PeersScreen extends StatefulWidget {
  final Peering peering;

  const PeersScreen({super.key, required this.peering});

  @override
  State<PeersScreen> createState() => _PeersScreenState();
}

class _PeersScreenState extends State<PeersScreen> {
  final _publicKey = TextEditingController();
  MembershipQuery? _members;
  List<PublicKey> get _peers => _members?.activePeers() ?? [];
  bool _loading = true;
  bool _saving = false;
  String? _loadError;
  String? _inputError;
  String? _saveError;

  bool get _available => !_loading && !_saving && _loadError == null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final members = await widget.peering.membership;
      if (!mounted) return;
      setState(() {
        _members = members;
        _loading = false;
      });
    } on Exception {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = 'Could not load peers. Try again.';
        });
      }
    }
  }

  Future<void> _add() async {
    if (!_available) return;
    PublicKey key;
    try {
      key = PublicKey.fromString(_publicKey.text.trim());
    } on FormatException {
      setState(() => _inputError = 'Enter a valid public key');
      return;
    } on ArgumentError {
      // PublicKey rejects decoded input that is not exactly 32 bytes.
      setState(() => _inputError = 'Enter a valid public key');
      return;
    }
    if (_members!.getPeer(key) != null) {
      setState(() => _inputError = 'Peer already exists');
      return;
    }
    await _persist(
      () => widget.peering.acceptPeer(key),
      success: 'Peer added',
      failure: 'Could not add peer. Try again.',
      clearInput: true,
    );
  }

  Future<void> _remove(PublicKey key) => _persist(
    () => widget.peering.removePeer(key),
    success: 'Peer removed',
    failure: 'Could not remove peer. Try again.',
  );

  Future<void> _persist(
    Future<void> Function() save, {
    required String success,
    required String failure,
    bool clearInput = false,
  }) async {
    if (!_available) return;
    setState(() {
      _saving = true;
      _saveError = null;
      _inputError = null;
    });
    try {
      await save();
    } on Exception {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = failure;
        });
      }
      return;
    }
    if (!mounted) return;
    if (clearInput) _publicKey.clear();
    await _load();
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(success), duration: const Duration(seconds: 2)),
    );
  }

  @override
  void dispose() {
    _publicKey.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      appBar: AppBar(title: const Text('Peers')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text('Saved peers', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (_loading)
            const Text('Loading…')
          else if (_loadError != null) ...[
            Text(_loadError!),
            TextButton(onPressed: _load, child: const Text('Retry')),
          ] else if (_peers.isEmpty)
            const Text('No peers')
          else
            for (final peer in _peers)
              ListTile(
                key: ValueKey(peer),
                contentPadding: EdgeInsets.zero,
                title: SelectableText(peer.toString()),
                trailing: TextButton(
                  onPressed: _available ? () => _remove(peer) : null,
                  child: const Text('Remove'),
                ),
              ),
          if (_saveError != null) Text(_saveError!),
          const SizedBox(height: 24),
          Card(
            margin: EdgeInsets.zero,
            elevation: 0,
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Add peer',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _publicKey,
                    enabled: _available,
                    onChanged: (_) => setState(() {
                      _inputError = null;
                      _saveError = null;
                    }),
                    decoration: InputDecoration(
                      labelText: 'Public key',
                      border: const OutlineInputBorder(),
                      errorText: _inputError,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _available ? _add : null,
                    child: const Text('Add'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
