enum ProxyCloseReason {
  normal(1000),
  protocolMismatch(4000),
  roomFull(4001),
  timeout(4002),
  badMessage(4003),
  streamError(4011);

  const ProxyCloseReason(this.value);
  final int value;
}
