/// Connection initialization carried in HTTP headers.
class ProxyInit {
  /// Required WebSocket subprotocol.
  static const subprotocol = 'claudare-0';

  /// Routing scope shared by peers.
  final String group;

  const ProxyInit({required this.group});

  Map<String, String> toHeaders() => {'claudare-group': group};

  factory ProxyInit.fromHeaders(Map<String, String> headers) {
    final group = headers['claudare-group'];
    if (group == null || group.trim().isEmpty || group.contains('/')) {
      throw const FormatException('Invalid group');
    }
    return ProxyInit(group: group);
  }
}
