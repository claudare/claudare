import 'dart:async';

/// Creates a cancellable, one-shot timer.
typedef TransportTimerFactory = Timer Function(Duration delay, void Function());

/// Tracks incoming and outgoing inactivity independently for one socket.
class ProxyHeartbeat {
  final TransportTimerFactory _schedule;
  final void Function() _keepalive;
  final void Function() _timeout;
  Timer? _idle;
  Timer? _expiry;

  new(this._schedule, this._keepalive, this._timeout) {
    sent();
    received();
  }

  void sent() {
    _idle?.cancel();
    _idle = _schedule(const Duration(seconds: 10), _keepalive);
  }

  void received() {
    _expiry?.cancel();
    _expiry = _schedule(const Duration(seconds: 20), _timeout);
  }

  void close() {
    _idle?.cancel();
    _expiry?.cancel();
  }
}
