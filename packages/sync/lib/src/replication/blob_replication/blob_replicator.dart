import 'dart:async';
import 'dart:typed_data';

import 'package:cqrs/cqrs.dart';

import '../../replication_session.dart';
import '../../sync_defaults.dart';
import 'blob_replication_exception.dart';
import 'blob_replication_message.dart';
import 'blob_replication_message_codec.dart';

/// Starts a fresh pending blob scan for each peer. Stores remain caller-owned.
class BlobReplicationFactory implements ReplicationSessionFactory {
  final EventStoreBlobReplication eventStore;
  final BlobStore? blobStore;
  final Timer Function(Duration delay, void Function() callback) timerFactory;
  final Duration retryInterval;

  new({
    required this.eventStore,
    required this.blobStore,
    this.retryInterval = SyncDefaults.blobRetryInterval,
    this.timerFactory = Timer.new,
  }) {
    if (retryInterval <= Duration.zero) {
      throw ArgumentError.value(retryInterval, 'retryInterval');
    }
  }

  @override
  String get name => 'blobs';

  @override
  void create(ReplicationSessionContext ctx) {
    BlobReplicator(ctx, this);
  }
}

/// Pulls pending blobs and serves complete bytes over one protocol session.
/// Null storage disables downloads and responds to requests with missing.
class BlobReplicator {
  static final _codec = BlobReplicationMessageCodec();

  final ReplicationSessionContext _ctx;
  final BlobReplicationFactory _factory;
  final EventStoreBlobReplication _eventStore;
  final BlobStore? _blobStore;
  Timer? _retryTimer;
  Completer<BlobReplicationMessage?>? _response;
  String? _requested;
  int _cursor = 0;
  bool _serving = false;
  bool _scanning = false;
  bool _wakePending = false;
  bool _missed = false;
  bool _rescanPending = false;

  new(this._ctx, this._factory)
    : _eventStore = _factory.eventStore,
      _blobStore = _factory.blobStore {
    _ctx.listen(_receive);
    if (_ctx.closed || _blobStore == null) return;
    final changes = _eventStore.blobChanges.listen(
      (_) => _wake(),
      onError: _ctx.failure,
    );
    _ctx.onClose(() {
      _retryTimer?.cancel();
      _response?.complete(null);
      return changes.cancel();
    });
    _wake();
  }

  void _wake({bool fromBeginning = false}) {
    if (_ctx.closed) return;
    _wakePending = true;
    _rescanPending |= fromBeginning;
    if (_scanning) return;
    _scanning = true;
    unawaited(_ctx.guard(_scan));
  }

  Future<void> _scan() async {
    do {
      _wakePending = false;
      if (_rescanPending) {
        _rescanPending = false;
        _cursor = 0;
        _missed = false;
      }
      await _scanPass();
      if (_ctx.closed) return;
    } while (_wakePending);
    if (_missed) {
      _retryTimer ??= _factory.timerFactory(_factory.retryInterval, () {
        _retryTimer = null;
        _wake(fromBeginning: true);
      });
    }
    _scanning = false;
  }

  Future<void> _scanPass() async {
    while (!_ctx.closed) {
      final page = await _eventStore.getNextBlobMetadatas(_cursor, 1);
      if (_ctx.closed || page.data.isEmpty) return;
      final metadata = page.data.single;
      _cursor = page.next!;
      if (metadata is BlobDeleted) continue;

      final id = metadata.blobId;
      _validateBlobId(id);
      if (await _blobStore!.get(id) != null) continue;
      if (_ctx.closed) return;
      final response = await _request(id);
      if (_ctx.closed || response == null) return;
      if (response is BlobReplicationMessageMissing) {
        _missed = true;
        continue;
      }
      final position = _cursor - 1;
      if (!await _stillCreated(position, id) || _ctx.closed) continue;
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

  FutureOr<void> _receive(Uint8List data) {
    final message = _codec.fromBinary(data);
    if (message is BlobReplicationMessageRequest) {
      if (_serving) {
        throw const BlobReplicationException('Overlapping blob request');
      }
      _serving = true;
      return _serve(message.blobId);
    }
    final response = _response;
    if (response == null || message.blobId != _requested) {
      throw const BlobReplicationException('Unexpected blob response');
    }
    _response = null;
    _requested = null;
    response.complete(message);
  }

  Future<void> _serve(String blobId) async {
    _validateBlobId(blobId);
    final bytes = await _blobStore?.get(blobId);
    if (_ctx.closed) return;
    _serving = false;
    _send(
      bytes == null
          ? BlobReplicationMessageMissing(blobId: blobId)
          : BlobReplicationMessageData(blobId: blobId, bytes: bytes),
    );
  }

  void _send(BlobReplicationMessage message) =>
      _ctx.send(_codec.toBinary(message));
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
