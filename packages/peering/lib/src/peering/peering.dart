import 'dart:async';
import 'dart:convert';

import 'package:claudare_crypto/crypto.dart';
import 'package:id_generator/uuid.dart';
import 'package:mutex/mutex.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:transport_proxy/transport_proxy.dart';

import '../peering_store/peering_store.dart';

part 'state.dart';

/// Public metadata of an active device.
class PeerData {
  final PublicKey publicKey;
  final Uuid4 discoveryId;
  final String name;

  new({required this.publicKey, required this.discoveryId, required this.name});
}

enum PeerStatus { active, removed, unknown }

/// Local view of device membership and shared transport settings.
class Peering {
  final PublicKey ownPublicKey;
  final PeeringStore _store;
  PeeringState _state;
  final _mutex = Mutex();
  final _changes = StreamController<PublicKey>.broadcast();

  Peering._(this._store, this.ownPublicKey, this._state);

  /// Opens one instance per store, preserving any removal of this device.
  static Future<Peering> create(
    PeeringStore store,
    PublicKey ownPublicKey, [
    Uuid4? discoveryId,
  ]) async {
    var state = await store.get() ?? PeeringState._({}, {}, null);
    if (!state._peers.containsKey(ownPublicKey) &&
        !state._removed.contains(ownPublicKey)) {
      state = state._withPeer(
        ownPublicKey,
        discoveryId ?? Uuid4.random(),
        '',
        0,
      );
      await store.set(state);
    }
    return Peering._(store, ownPublicKey, state);
  }

  /// Notifies of state changes
  ///
  /// Local edits and pairing imports publish [ownPublicKey]. Replicated
  /// changes publish the sending peer's key.
  Stream<PublicKey> get changes => _changes.stream;

  String get name => _state._peers[ownPublicKey]?.name ?? '';
  bool get isRemoved => _state._removed.contains(ownPublicKey);
  ProxyTransportConfig? get proxyConfig => _state._proxy?.config;

  /// Local metadata. Throws [StateError] after this device is removed.
  PeerData get ownData {
    final current = _state._peers[ownPublicKey];
    if (current == null) {
      throw StateError('Own state was not found');
    }
    return PeerData(
      publicKey: ownPublicKey,
      discoveryId: current.discoveryId,
      name: current.name,
    );
  }

  List<PeerData> get activePeers => List.unmodifiable([
    for (final entry in _state._peers.entries)
      if (entry.key != ownPublicKey)
        PeerData(
          publicKey: entry.key,
          discoveryId: entry.value.discoveryId,
          name: entry.value.name,
        ),
  ]);

  /// Returns the unique active remote key for [discoveryId], or null.
  PublicKey? getPublicKeyFromDiscoveryId(Uuid4 discoveryId) {
    PublicKey? result;
    for (final entry in _state._peers.entries) {
      if (entry.value.discoveryId != discoveryId) continue;
      if (entry.key == ownPublicKey || result != null) return null;
      result = entry.key;
    }
    return result;
  }

  PeerStatus getPeerStatus(PublicKey publicKey) {
    _checkRemote(publicKey);
    if (_state._removed.contains(publicKey)) return PeerStatus.removed;
    return _state._peers.containsKey(publicKey)
        ? PeerStatus.active
        : PeerStatus.unknown;
  }

  void _checkRemote(PublicKey key) {
    if (key == ownPublicKey) throw ArgumentError('Expected another device');
  }

  Future<void> changeName(String name) => _write((state) {
    final current = state._peers[ownPublicKey]!;
    if (current.name == name) return state;
    return state._withPeer(
      ownPublicKey,
      current.discoveryId,
      name,
      current.version + 1,
    );
  });

  Future<void> removePeer(PublicKey publicKey) => _write((state) {
    _checkRemote(publicKey);
    if (state._removed.contains(publicKey)) return state;
    return PeeringState._({...state._peers}..remove(publicKey), {
      ...state._removed,
      publicKey,
    }, state._proxy);
  });

  /// A disabled proxy keeps its version so stale snapshots cannot enable it.
  Future<void> updateProxyConfig(ProxyTransportConfig? config) =>
      _write((state) {
        if (proxyConfig == config) return state;
        return PeeringState._(
          state._peers,
          state._removed,
          _Proxy(
            config: config,
            version: (state._proxy?.version ?? 0) + 1,
            writer: ownPublicKey,
          ),
        );
      });

  PeeringState getReplicationData() => _state;

  /// Merges a snapshot from an admitted [source], or a pairing import when
  /// [source] is omitted.
  Future<void> mergeReplicationData(PeeringState data, {PublicKey? source}) =>
      _write((state) => state._merge(data), source: source);

  Future<void> _write(
    PeeringState Function(PeeringState) update, {
    PublicKey? source,
  }) {
    return _mutex.protect(() async {
      // do not let inactive peers write state
      if (source != null && getPeerStatus(source) != PeerStatus.active) {
        return;
      }
      // when this device is removed, it should not update itself
      if (source == null && isRemoved) {
        throw StateError('This device was removed');
      }
      final next = update(_state);
      if (identical(next, _state)) return;
      await _store.set(next);
      _state = next;
      _changes.add(source ?? ownPublicKey);
    });
  }
}
