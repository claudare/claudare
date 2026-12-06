/// The proxy endpoint and group shared by peers.
class ProxyTransportConfig {
  static final _invalidGroup = RegExp(r'[^0-9a-zA-Z]');

  /// Is [group] valid?
  static bool isValidGroup(String group) =>
      group.isNotEmpty && !_invalidGroup.hasMatch(group);

  final String url;
  final String group;

  /// Creates an enabled proxy configuration.
  new({required this.url, required this.group}) {
    if (url == '' && group == '') return;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty ||
        !isValidGroup(group)) {
      throw const FormatException('Invalid proxy configuration');
    }
  }

  bool get isDefined => url.isNotEmpty;

  /// Creates a disabled proxy configuration.
  new undefined() : url = '', group = '';
}
