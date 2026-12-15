import 'package:claudare_crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/screens/settings/pairing_scanner_screen.dart';
import 'package:peering/peering.dart';

/// Adds a device by scanning its QR code or entering its public key.
class PairThisDeviceScreen extends StatefulWidget {
  final Peering peering;
  const PairThisDeviceScreen({super.key, required this.peering});

  @override
  State<PairThisDeviceScreen> createState() => _PairThisDeviceScreenState();
}

class _PairThisDeviceScreenState extends State<PairThisDeviceScreen> {
  final _key = TextEditingController();
  bool _saving = false;
  bool _scanning = false;
  PairingMessage? _pendingPairing;
  bool _restartPending = false;
  String? _error;
  String? _scanError;

  Future<void> _scan() async {
    if (_scanning || _saving) return;
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    final message = await Navigator.of(context).push<PairingMessage>(
      MaterialPageRoute(builder: (context) => const PairingScannerScreen()),
    );
    if (!mounted) return;
    setState(() => _scanning = false);
    if (message == null) return;
    _pendingPairing = message;
    await _savePairing();
  }

  Future<void> _savePairing() async {
    if (_saving) return;
    final message = _pendingPairing!;
    final sync = NoteSyncProvider.maybeOf(context);
    setState(() {
      _saving = true;
      _scanError = null;
    });
    try {
      if (!_restartPending) {
        final membership = await widget.peering.membership;
        final peer = membership.getPeer(message.initiator);
        final rejection = switch (peer) {
          _ when membership.ownPeer()?.actor == message.initiator =>
            'This QR code belongs to this device.',
          PeerData(removed: true) => 'This device was removed.',
          _ => null,
        };
        if (rejection != null) {
          if (mounted) {
            setState(() {
              _pendingPairing = null;
              _scanError = rejection;
            });
          }
          return;
        }
        if (peer?.accepted != true) {
          await widget.peering.acceptPeer(message.initiator);
        }
        if ((peer == null || peer.name.isEmpty) && message.name.isNotEmpty) {
          await widget.peering.renamePeer(message.initiator, message.name);
        }
        if (message.relay case final relay?) {
          final config = (await widget.peering.transport).proxyConfig();
          if (config?.url != relay.url || config?.group != relay.group) {
            await widget.peering.updateProxyTransport(
              ProxyTransportConfig(url: relay.url, group: relay.group),
            );
          }
        }
        _restartPending = true;
      }
      await sync?.restartSync();
      if (mounted) Navigator.of(context).pop();
    } on Exception {
      if (mounted) {
        setState(() {
          _scanError = _restartPending
              ? 'Pairing saved. Could not restart sync.'
              : 'Could not save pairing. Try again.';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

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
      appBar: AppBar(title: const Text('Pair this device')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (!kIsWeb) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.qr_code_scanner),
              title: const Text('Scan QR code'),
              onTap: _saving || _scanning || _pendingPairing != null
                  ? null
                  : _scan,
            ),
            if (_scanError case final error?) Text(error),
            if (_pendingPairing != null && !_saving)
              TextButton(
                onPressed: _savePairing,
                child: Text(
                  _restartPending ? 'Retry restart' : 'Retry pairing',
                ),
              ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _key,
            enabled: !_saving && _pendingPairing == null,
            onChanged: (_) => setState(() => _error = null),
            decoration: InputDecoration(
              labelText: 'Public key',
              errorText: _error,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving || _pendingPairing != null ? null : _add,
            child: const Text('Add'),
          ),
        ],
      ),
    ),
  );
}
