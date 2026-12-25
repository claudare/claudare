/// Connection initialization carried in HTTP headers.
class ProxyInit {
  /// A random routing identifier for this socket.
  final String transportId;

  /// Routing scope shared by peers.
  final String group;

  const ProxyInit({required this.transportId, required this.group});

  Map<String, String> toHeaders() => {
    'claudare-transport-id': transportId,
    'claudare-group': group,
  };

  factory ProxyInit.fromHeaders(Map<String, String> headers) {
    final transportId = headers['claudare-transport-id'];
    final group = headers['claudare-group'];
    if (transportId == null ||
        transportId.trim().isEmpty ||
        transportId.contains('/') ||
        group == null ||
        group.trim().isEmpty ||
        group.contains('/')) {
      throw const FormatException('Invalid transport ID or group');
    }
    return ProxyInit(transportId: transportId, group: group);
  }
}
