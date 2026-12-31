enum ProxyCloseReason {
  normal(1000),
  badMessage(4001),
  roomFull(4002),
  timeout(4003),
  streamError(4011);

  const ProxyCloseReason(this.value);
  final int value;
}
