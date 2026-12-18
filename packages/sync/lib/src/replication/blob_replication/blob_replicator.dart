import 'dart:async';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:stream_channel/stream_channel.dart';

import '../../sync_defaults.dart';
import 'blob_replication_exception.dart';
import 'blob_replication_message.dart';
import 'blob_replication_message_codec.dart';

/// Pulls pending blobs and serves complete bytes over one protocol session.
///
/// Null storage disables downloads and responds to requests with missing.
/// Requests wait for a matching response or session closure.
/// Observe [run] for failures and create a new worker and channel to restart.
/// Each worker starts its pending scan from zero.
/// Injected stores remain caller-owned.
class BlobReplicator {
  static const _codec = BlobReplicationMessageCodec();

  final StreamChannel<Uint8List> _channel;
  final EventStoreBlobReplication _eventStore;
  final BlobStore? _blobStore;
  final Logger _logger;
  final Timer Function(Duration delay, void Function() callback) _timerFactory;
  final Duration retryInterval;
  final _done = Completer<void>();

  StreamSubscription<Uint8List>? _data;
  StreamSubscription<BlobChange>? _changes;
  Timer? _retryTimer;
  Completer<BlobReplicationMessage?>? _response;
  String? _requested;
  Future<void>? _closing;
  Object? _failure;
  StackTrace? _failureStack;
  int _cursor = 0;
  bool _started = false;
  bool _closed = false;
  bool _serving = false;
  bool _scanning = false;
  bool _wakePending = false;
  bool _missed = false;
  bool _rescanPending = false;

  BlobReplicator({
    required this._channel,
    required this._eventStore,
    required this._blobStore,
    required this._logger,
    this.retryInterval = SyncDefaults.blobRetryInterval,
    this._timerFactory = Timer.new,
  }) {
    if (retryInterval <= Duration.zero) {
      throw ArgumentError.value(retryInterval, 'retryInterval');
    }
  }

  /// Starts once and completes on closure, or fails with the original error.
  /// Blob metadata changes wake the scan without waiting for periodic retries.
  Future<void> run() {
    if (_started) throw StateError('BlobReplicator has already been started');
    _started = true;
    try {
      unawaited(
        _channel.sink.done.then<void>((_) {
          unawaited(close());
        }, onError: _fail),
      );
      _data = _channel.stream.listen(
        _receive,
        onError: _fail,
        onDone: () => unawaited(close()),
      );
      if (_blobStore != null) {
        _changes = _eventStore.blobChanges.listen(
          (_) => _wake(),
          onError: _fail,
        );
        _wake();
      }
    } catch (error, stack) {
      _fail(error, stack);
    }
    return _done.future;
  }

  void _wake({bool fromBeginning = false}) {
    if (_closed || _blobStore == null) return;
    _wakePending = true;
    _rescanPending |= fromBeginning;
    if (_scanning) return;
    _scanning = true;
    unawaited(_scan());
  }

  Future<void> _scan() async {
    try {
      do {
        _wakePending = false;
        if (_rescanPending) {
          _rescanPending = false;
          _cursor = 0;
          _missed = false;
        }
        await _scanPass();
        if (_closed) return;
      } while (_wakePending);
      if (_missed) {
        _retryTimer ??= _timerFactory(retryInterval, () {
          _retryTimer = null;
          _wake(fromBeginning: true);
        });
      }
    } catch (error, stack) {
      _fail(error, stack);
    } finally {
      _scanning = false;
    }
  }

  Future<void> _scanPass() async {
    while (!_closed) {
      final page = await _eventStore.getNextBlobMetadatas(_cursor, 1);
      if (_closed || page.data.isEmpty) return;
      final metadata = page.data.single;
      _cursor = page.next!;
      if (metadata is BlobDeleted) continue;

      final id = metadata.blobId;
      _validateBlobId(id);
      if (await _blobStore!.get(id) != null) continue;
      if (_closed) return;
      final response = await _request(id);
      if (_closed || response == null) return;
      if (response is BlobReplicationMessageMissing) {
        _missed = true;
        continue;
      }
      final position = _cursor - 1;
      if (!await _stillCreated(position, id) || _closed) continue;
      await _blobStore.save(id, (response as BlobReplicationMessageData).bytes);
      // A deletion can commit while the byte store is writing.
      if (!await _stillCreated(position, id)) await _blobStore.delete(id);
    }
  }

  Future<bool> _stillCreated(int position, String id) async {
    final page = await _eventStore.getNextBlobMetadatas(position, 1);
    return page.next == position + 1 &&
        page.data.single is BlobCreated &&
        page.data.single.blobId == id;
  }

  Future<BlobReplicationMessage?> _request(String blobId) {
    final response = _response = Completer<BlobReplicationMessage?>();
    _requested = blobId;
    _send(BlobReplicationMessageRequest(blobId: blobId));
    return response.future;
  }

  void _receive(Uint8List data) {
    if (_closed) return;
    final BlobReplicationMessage message;
    try {
      message = _codec.decode(data);
    } catch (error, stack) {
      _fail(error, stack);
      return;
    }
    if (message is BlobReplicationMessageRequest) {
      if (_serving) {
        _fail(
          const BlobReplicationException('Overlapping blob request'),
          StackTrace.current,
        );
      } else {
        _serving = true;
        unawaited(_serve(message.blobId));
      }
      return;
    }
    final response = _response;
    if (response == null || message.blobId != _requested) {
      _fail(
        const BlobReplicationException('Unexpected blob response'),
        StackTrace.current,
      );
      return;
    }
    _response = null;
    _requested = null;
    response.complete(message);
  }

  Future<void> _serve(String blobId) async {
    try {
      _validateBlobId(blobId);
      final bytes = await _blobStore?.get(blobId);
      if (_closed) return;
      _serving = false;
      _send(
        bytes == null
            ? BlobReplicationMessageMissing(blobId: blobId)
            : BlobReplicationMessageData(blobId: blobId, bytes: bytes),
      );
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _send(BlobReplicationMessage message) =>
      _channel.sink.add(_codec.encode(message));

  void _recordFailure(Object error, StackTrace stack) {
    if (_failure != null) return;
    _failure = error;
    _failureStack = stack;
    final reason = error is BlobReplicationException
        ? error.message
        : error.runtimeType.toString();
    _logger.error('Blob replication failed: $reason', null, stack);
  }

  void _fail(Object error, StackTrace stack) {
    if (_closed) return;
    _recordFailure(error, stack);
    unawaited(close());
  }

  /// Stops both directions and releases subscriptions and pending requests.
  /// An in-flight save still checks for a concurrent deletion.
  Future<void> close() {
    if (!_started) throw StateError('BlobReplicator has not been started');
    if (_closed) return _closing!;
    _closed = true;
    _retryTimer?.cancel();
    _response?.complete(null);
    _response = null;
    _requested = null;
    return _closing = Future<void>.microtask(_cleanup);
  }

  Future<void> _cleanup() async {
    await Future.wait([
      _cleanupOperation(_channel.sink.close),
      _cleanupOperation(() async => _data?.cancel()),
      _cleanupOperation(() async => _changes?.cancel()),
    ]);
    final failure = _failure;
    if (failure == null) {
      _done.complete();
    } else {
      _done.completeError(failure, _failureStack);
    }
  }

  Future<void> _cleanupOperation(Future<void> Function() operation) async {
    try {
      await operation();
    } catch (error, stack) {
      _recordFailure(error, stack);
    }
  }
}

// Peer-supplied IDs also serve as filenames in FileBlobStore.
void _validateBlobId(String id) {
  if (id.isEmpty ||
      id == '.' ||
      id == '..' ||
      id.contains(RegExp(r'[/\\:\x00]'))) {
    throw const BlobReplicationException('Invalid blob ID');
  }
}
