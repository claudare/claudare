part of 'peering.dart';

class _Peer {
  final String name;
  final Uuid4 discoveryId;
  final int version;

  new({required this.name, required this.discoveryId, required this.version});
}

class _Proxy {
  final ProxyTransportConfig? config;
  final int version;
  final PublicKey writer;

  new({required this.config, required this.version, required this.writer});
}

/// Encodes and decodes peering snapshots.
class PeeringStateBinaryCodec extends BinaryCodec<PeeringState> {
  PeeringStateBinaryCodec()
    : super(
        encode: (message, writer) => message.encode(writer),
        decode: PeeringState.decode,
      );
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

  PeeringState _withPeer(
    PublicKey key,
    Uuid4 discoveryId,
    String name,
    int version,
  ) => PeeringState._(
    {
      ..._peers,
      key: _Peer(discoveryId: discoveryId, name: name, version: version),
    },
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

  void encode(BinaryWriter w) {
    w.writeMap(_peers, (entry) {
      entry.key.encode(w);
      entry.value.discoveryId.encode(w);
      w.writeVarString(entry.value.name);
      w.writeVarUint(entry.value.version);
    });

    w.writeSet(_removed, (elem) => elem.encode(w));

    w.writeNullable(_proxy, (proxy) {
      proxy.writer.encode(w);
      w.writeVarUint(proxy.version);
      w.writeNullable(proxy.config, (config) => config.encode(w));
    });
  }

  factory decode(BinaryReader r) {
    try {
      return PeeringState._(
        r.readMap(
          (r) => MapEntry(
            PublicKey.decode(r),
            _Peer(
              discoveryId: Uuid4.decode(r),
              name: r.readVarString(),
              version: r.readVarUint(),
            ),
          ),
        ),
        r.readSet((r) => PublicKey.decode(r)),
        r.readNullable(
          (r) => _Proxy(
            writer: PublicKey.decode(r),
            version: r.readVarUint(),
            config: r.readNullable(ProxyTransportConfig.decode),
          ),
        ),
      );
    } on RangeError catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const FormatException('Invalid peering snapshot'),
        stackTrace,
      );
    }
  }

  String toBase64() {
    final binary = PeeringStateBinaryCodec().toBinary(this);
    return base64Encode(binary);
  }

  factory fromBase64(String source) {
    final binary = base64Decode(source);
    return PeeringStateBinaryCodec().fromBinary(binary);
  }
}
