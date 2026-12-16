/// The proxy endpoint and group shared by peers.
class ProxyTransportConfig {
  static final _invalidGroup = RegExp(r'[^0-9a-zA-Z]');

  /// Is [group] valid?
  static bool isValidGroup(String group) =>
      group.isNotEmpty && !_invalidGroup.hasMatch(group);

  static bool isValidUrl(String url) {
    final uri = Uri.tryParse(url);
    return (uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'ws' || uri.scheme == 'wss'));
  }

  static bool isValid(ProxyTransportConfig config) =>
      isValidUrl(config.url) && isValidGroup(config.group);

  final String url;
  final String group;

  /// Creates an enabled proxy configuration.
  new({required this.url, required this.group}) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty ||
        !isValidGroup(group)) {
      throw const FormatException('Invalid proxy configuration');
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ProxyTransportConfig && url == other.url && group == other.group;

  @override
  int get hashCode => Object.hash(url, group);
}
