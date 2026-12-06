/// The proxy endpoint and group shared by peers.
class ProxyTransportConfig {
  final String url;
  final String group;

  new({required this.url, required this.group});

  bool get isDefined => url.isNotEmpty;

  new undefined() : url = '', group = '';
}
