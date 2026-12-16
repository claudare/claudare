part of 'peering.dart';

class _Peer {
  final String name;
  final int version;

  new({required this.name, required this.version});
}

class _Proxy {
  final ProxyTransportConfig? config;
  final int version;
  final PublicKey writer;

  new({required this.config, required this.version, required this.writer});
}

/// Immutable snapshot shared by storage and QR pairing.
class PeeringState {
  final Map<PublicKey, _Peer> _peers;
  final Set<PublicKey> _removed;
  final _Proxy? _proxy;

  PeeringState._(
    Map<PublicKey, _Peer> peers,
    Set<PublicKey> removed,
    this._proxy,
  ) : _peers = Map.unmodifiable(peers),
      _removed = Set.unmodifiable(removed);

  PeeringState _withPeer(PublicKey key, String name, int version) =>
      PeeringState._(
        {..._peers, key: _Peer(name: name, version: version)},
        _removed,
        _proxy,
      );

  PeeringState _merge(PeeringState other) {
    final removed = _removed.union(other._removed);
    final peers = {..._peers}..removeWhere((key, _) => removed.contains(key));
    var changed = removed.length != _removed.length;
    for (final entry in other._peers.entries) {
      if (removed.contains(entry.key)) continue;
      if (entry.value.version > (peers[entry.key]?.version ?? -1)) {
        peers[entry.key] = entry.value;
        changed = true;
      }
    }
    final incoming = other._proxy;
    final current = _proxy;
    if (incoming != null &&
        (current == null ||
            incoming.version > current.version ||
            (incoming.version == current.version &&
                incoming.writer > current.writer))) {
      return PeeringState._(peers, removed, incoming);
    }
    return changed ? PeeringState._(peers, removed, current) : this;
  }

  Uint8List toBytes() => JsonConverter.encode({
    'peers': {
      for (final entry in _peers.entries)
        entry.key.toString(): [entry.value.name, entry.value.version],
    },
    'removed': [for (final key in _removed) key.toString()],
    'proxy': switch (_proxy) {
      null => null,
      final proxy => {
        'writer': proxy.writer.toString(),
        'version': proxy.version,
        'url': proxy.config?.url,
        'group': proxy.config?.group,
      },
    },
  });

  factory PeeringState.fromBytes(Uint8List bytes) {
    const invalid = FormatException('Invalid peering snapshot');
    PublicKey parseKey(String value) {
      try {
        return PublicKey.fromString(value);
      } on ArgumentError {
        throw invalid;
      }
    }

    final json = JsonConverter.decode<Object?>(bytes);
    if (json case {
      'peers': final Map<String, dynamic> records,
      'removed': final List<dynamic> keys,
      'proxy': final proxy,
    }) {
      final removed = <PublicKey>{};
      for (final key in keys) {
        if (key is! String) throw invalid;
        removed.add(parseKey(key));
      }
      final peers = <PublicKey, _Peer>{};
      for (final entry in records.entries) {
        if (entry.value case [final String name, final int version]
            when version >= 0) {
          final key = parseKey(entry.key);
          if (!removed.contains(key)) {
            peers[key] = _Peer(name: name, version: version);
          }
        } else {
          throw invalid;
        }
      }
      final _Proxy? setting = switch (proxy) {
        null => null,
        {
          'writer': final String writer,
          'version': final int version,
          'url': final url,
          'group': final group,
        }
            when version > 0 =>
          _Proxy(
            writer: parseKey(writer),
            version: version,
            config: switch ((url, group)) {
              (null, null) => null,
              (final String endpoint, final String id) => ProxyTransportConfig(
                url: endpoint,
                group: id,
              ),
              _ => throw invalid,
            },
          ),
        _ => throw invalid,
      };
      return PeeringState._(peers, removed, setting);
    }
    throw invalid;
  }
}
