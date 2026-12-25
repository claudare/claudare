import 'dart:async';
import 'dart:typed_data';

import 'package:stream_channel/stream_channel.dart';

/// Exposes a bidirectional [channel] over an existing connection.
/// Writes call the sender synchronously. Messages passed to [receive] buffer
/// until the consumer subscribes.
class VirtualChannelController {
  bool _closed = false;
  late final StreamController<Uint8List> _incoming;
  late final _PeerSink _sink;
  late final StreamChannel<Uint8List> channel;

  VirtualChannelController(
    void Function(Uint8List) send,
    void Function() onClose,
  ) {
    void localClose() {
      if (_closed) return;
      close();
      onClose();
    }

    _incoming = StreamController<Uint8List>(sync: true, onCancel: localClose);
    _sink = _PeerSink(send, localClose);
    channel = StreamChannel.withCloseGuarantee(_incoming.stream, _sink);
  }

  void receive(Uint8List data) {
    if (!_closed) _incoming.add(data);
  }

  /// Remote or owner-initiated closure. Does not echo a local close.
  void close() {
    if (_closed) return;
    _closed = true;
    _sink.disconnect();
    // A handler may close the channel while receiving a message.
    scheduleMicrotask(() => unawaited(_incoming.close()));
  }
}

class _PeerSink implements StreamSink<Uint8List> {
  final void Function(Uint8List) _send;
  final void Function() _onClose;
  final _done = Completer<void>();
  bool _closed = false;
  StreamSubscription<Uint8List>? _source;
  Completer<void>? _adding;

  _PeerSink(this._send, this._onClose);

  @override
  Future<void> get done => _done.future;

  @override
  void add(Uint8List data) {
    if (_closed) return;
    if (_adding != null) throw StateError('Already adding a stream');
    _send(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    if (_closed) return;
    if (_adding != null) throw StateError('Already adding a stream');
    _done.completeError(error, stackTrace);
    _onClose();
  }

  @override
  Future<void> addStream(Stream<Uint8List> stream) {
    if (_closed) return Future.value();
    if (_adding != null) throw StateError('Already adding a stream');
    final adding = _adding = Completer<void>();
    _source = stream.listen(
      _send,
      onError: (Object error, StackTrace stack) {
        if (!adding.isCompleted) adding.completeError(error, stack);
        _onClose();
      },
      onDone: () {
        _source = null;
        _adding = null;
        if (!adding.isCompleted) adding.complete();
      },
    );
    return adding.future;
  }

  @override
  Future<void> close() {
    _onClose();
    return done;
  }

  void disconnect() {
    if (_closed) return;
    _closed = true;
    final source = _source;
    _source = null;
    final adding = _adding;
    _adding = null;
    if (source != null && adding != null) {
      final cancelled = source.cancel();
      if (!adding.isCompleted) {
        adding.complete(cancelled);
      } else {
        _done.complete(cancelled);
      }
    }
    if (!_done.isCompleted) _done.complete();
  }
}
