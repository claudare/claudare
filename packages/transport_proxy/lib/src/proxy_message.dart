import 'package:id_generator/uuid.dart';

/// Discovery is broadcast. All other messages address a single transport.
sealed class ProxyMessage {
  /// Destination socket on send, sender socket on receipt.
  /// Only outgoing discovery announcements omit this value.
  int? get socketId;

  const ProxyMessage();

  /// The relay supplies [senderSocket] from the registered socket.
  Map<String, dynamic> toJson({int? senderSocket}) => {
    if (this case ProxyMessageDiscovery(:final discoveryId))
      'discoveryId': discoveryId,
    'socketId': ?(senderSocket ?? socketId),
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

    int number(String name) {
      final value = json[name];
      if (value is int && value > 0) return value;
      throw FormatException('Invalid $name');
    }

    int socket() => number('socketId');
    return switch (json['type']) {
      'discovery' => ProxyMessageDiscovery(
        discoveryId: Uuid4.fromString(field('discoveryId')).toString(),
        socketId: json.containsKey('socketId') ? socket() : null,
      ),
      'connectRequest' => ProxyMessageConnectRequest(socketId: socket()),
      'connect' => ProxyMessageConnect(
        socketId: socket(),
        connectionId: number('connectionId'),
      ),
      'data' => ProxyMessageData(
        socketId: socket(),
        connectionId: number('connectionId'),
        data: field('data'),
      ),
      'disconnect' => ProxyMessageDisconnect(
        socketId: socket(),
        connectionId: number('connectionId'),
      ),
      _ => throw const FormatException('Unknown proxy message type'),
    };
  }
}

class ProxyMessageDiscovery extends ProxyMessage {
  final String discoveryId;
  @override
  final int? socketId;

  const ProxyMessageDiscovery({required this.discoveryId, this.socketId});
}

/// A frame addressed to one socket within the sender's group.
sealed class ProxyDirectMessage extends ProxyMessage {
  @override
  final int socketId;

  const ProxyDirectMessage({required this.socketId});
}

/// Asks the peer with the smaller discovery ID to initiate a connection.
class ProxyMessageConnectRequest extends ProxyDirectMessage {
  const ProxyMessageConnectRequest({required super.socketId});
}

/// Opens a virtual channel numbered consecutively per remote socket.
class ProxyMessageConnect extends ProxyDirectMessage {
  final int connectionId;

  const ProxyMessageConnect({
    required super.socketId,
    required this.connectionId,
  });
}

class ProxyMessageData extends ProxyDirectMessage {
  final int connectionId;
  final String data;

  const ProxyMessageData({
    required super.socketId,
    required this.connectionId,
    required this.data,
  });
}

class ProxyMessageDisconnect extends ProxyDirectMessage {
  final int connectionId;

  const ProxyMessageDisconnect({
    required super.socketId,
    required this.connectionId,
  });
}
