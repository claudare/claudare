/// Discovery is broadcast. All other messages address a single transport.
sealed class ProxyMessage {
  /// Destination on send, socket's sender ID on receipt.
  final String transportId;

  const ProxyMessage({required this.transportId});

  /// The relay supplies [sender] from the socket's initialization headers.
  Map<String, dynamic> toJson({String? sender}) => {
    'transportId': sender ?? transportId,
    'type': switch (this) {
      ProxyMessageDiscovery() => 'discovery',
      ProxyMessageConnectRequest() => 'connectRequest',
      ProxyMessageConnect() => 'connect',
      ProxyMessageData() => 'data',
      ProxyMessageDisconnect() => 'disconnect',
    },
    if (this case ProxyMessageConnect(:final connectionId))
      'connectionId': connectionId,
    if (this case ProxyMessageData(:final connectionId, :final data)) ...{
      'connectionId': connectionId,
      'data': data,
    },
    if (this case ProxyMessageDisconnect(:final connectionId))
      'connectionId': connectionId,
  };

  factory ProxyMessage.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Expected a proxy message');
    }
    String field(String name) {
      final value = json[name];
      if (value is String) {
        return value;
      }
      throw FormatException('Invalid $name');
    }

    int connectionId() {
      final value = json['connectionId'];
      if (value is int && value > 0) return value;
      throw const FormatException('Invalid connection ID');
    }

    final id = field('transportId');
    if (id.contains('/')) throw const FormatException('Invalid transport ID');
    return switch (json['type']) {
      'discovery' => ProxyMessageDiscovery(transportId: id),
      'connectRequest' => ProxyMessageConnectRequest(transportId: id),
      'connect' => ProxyMessageConnect(
        transportId: id,
        connectionId: connectionId(),
      ),
      'data' => ProxyMessageData(
        transportId: id,
        connectionId: connectionId(),
        data: field('data'),
      ),
      'disconnect' => ProxyMessageDisconnect(
        transportId: id,
        connectionId: connectionId(),
      ),
      _ => throw const FormatException('Unknown proxy message type'),
    };
  }
}

class ProxyMessageDiscovery extends ProxyMessage {
  const ProxyMessageDiscovery({required super.transportId});
}

/// Asks the peer with the smaller transport ID to initiate a connection.
class ProxyMessageConnectRequest extends ProxyMessage {
  const ProxyMessageConnectRequest({required super.transportId});
}

/// Opens a virtual channel. Each initiating transport numbers its connections
/// consecutively from one, sharing the counter across all peers.
class ProxyMessageConnect extends ProxyMessage {
  final int connectionId;

  const ProxyMessageConnect({
    required super.transportId,
    required this.connectionId,
  });
}

class ProxyMessageData extends ProxyMessage {
  final int connectionId;
  final String data;

  const ProxyMessageData({
    required super.transportId,
    required this.connectionId,
    required this.data,
  });
}

class ProxyMessageDisconnect extends ProxyMessage {
  final int connectionId;

  const ProxyMessageDisconnect({
    required super.transportId,
    required this.connectionId,
  });
}
