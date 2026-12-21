import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:stream_channel/stream_channel.dart';

/// Owns the channel and cleanup for one protocol session with [peer].
class ReplicationSessionContext {
  final PublicKey peer;
  final StreamChannel<Uint8List> _channel;
  final _done = Completer<void>();
  FutureOr<void> Function()? _cleanup;
  StreamSubscription<Uint8List>? _subscription;
  bool _closed = false;

  new({required this.peer, required this._channel}) {
    unawaited(_channel.sink.done.then<void>((_) => close(), onError: failure));
  }

  /// Completes after cleanup, reporting the original failure if any.
  Future<void> get done => _done.future;

  bool get closed => _closed;

  /// Starts the replicator and reports setup failures through [done].
  void start(ReplicationSessionFactory factory) {
    if (closed || _subscription != null) {
      throw StateError('Replication session cannot be started again');
    }
    try {
      factory.create(this);
    } catch (error, stack) {
      failure(error, stack);
    }
  }

  /// Registers one cleanup callback to run on closure or failure.
  ///
  /// Throws [StateError] if a callback is already registered or the context
  /// is closed.
  void onClose(FutureOr<void> Function() callback) {
    if (closed) throw StateError('Protocol is closed');
    if (_cleanup != null) throw StateError('Cleanup already registered');
    _cleanup = callback;
  }

  /// Runs [action] and stops the session if it throws or completes with an error.
  ///
  /// The error is reported through [done] rather than rethrown here.
  Future<void> guard(FutureOr<void> Function() action) =>
      Future<void>.sync(action).catchError(failure);

  /// Set [sequential] to wait for each handler before delivering more data.
  void listen(
    FutureOr<void> Function(Uint8List data) onData, {
    bool sequential = false,
  }) {
    if (closed) throw StateError('Protocol is closed');
    if (_subscription != null) throw StateError('Already listening');
    try {
      final subscription = _subscription = _channel.stream.listen(
        null,
        onError: failure,
        onDone: close,
      );
      subscription.onData((data) {
        if (closed) return;
        final handled = guard(() => onData(data));
        if (sequential && !closed) subscription.pause(handled);
      });
    } catch (error, stack) {
      failure(error, stack);
    }
  }

  /// Sends data to the peer. If the protocol is closed, the data is discarded.
  void send(Uint8List data) {
    if (closed) return;
    if (_subscription == null) throw StateError('Listen first');
    try {
      _channel.sink.add(data);
    } catch (error, stack) {
      failure(error, stack);
    }
  }

  /// Stops the session. Observe [done] for cleanup completion.
  void close() => _finish();

  /// Stops the session and reports the first failure through [done].
  void failure(Object error, [StackTrace? stackTrace]) =>
      _finish(error, stackTrace ?? StackTrace.current);

  void _finish([Object? error, StackTrace? stack]) {
    if (closed) return;
    _closed = true;
    _done.complete(_dispose(error, stack));
  }

  Future<void> _dispose(Object? error, StackTrace? stack) async {
    try {
      await Future.wait<void>([
        Future<void>.sync(_channel.sink.close),
        if (_subscription case final subscription?)
          Future<void>.sync(subscription.cancel),
        if (_cleanup case final callback?) Future<void>.sync(callback),
      ]);
    } catch (cleanupError, cleanupStack) {
      error ??= cleanupError;
      stack ??= cleanupStack;
    }
    if (error != null) Error.throwWithStackTrace(error, stack!);
  }
}

/// Starts a replication protocol for each new peer session.
abstract interface class ReplicationSessionFactory {
  /// Protocol name on the wire.
  String get name;

  void create(ReplicationSessionContext ctx);
}
