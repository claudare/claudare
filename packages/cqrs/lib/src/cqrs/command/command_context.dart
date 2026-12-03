import 'dart:typed_data';

import 'package:cqrs/src/cqrs/blob_metadata.dart';
import 'package:cqrs/src/cqrs/blob_store/blob_store.dart';
import 'package:cqrs/src/cqrs/command/command_dependency.dart';
import 'package:cqrs/src/cqrs/command/command_dependency_builder.dart';
import 'package:cqrs/src/cqrs/command/command_changes.dart';
import 'package:cqrs/src/cqrs/command/command_context_api.dart';
import 'package:cqrs/src/cqrs/command/command_id.dart';
import 'package:cqrs/src/cqrs/cqrs_runtime/log_player.dart';
import 'package:cqrs/src/cqrs/event/event_append.dart';
import 'package:cqrs/src/cqrs/event/encoded_event.dart';
import 'package:cqrs/src/cqrs/event/event_registry.dart';
import 'package:cqrs/src/cqrs/event_store/event_store.dart';
import 'package:cqrs/src/cqrs/exception/blob_not_enabled_exception.dart';
import 'package:cqrs/src/cqrs/exception/stream_already_exists_exception.dart';
import 'package:cqrs/src/cqrs/exception/stream_not_found_exception.dart';
import 'package:cqrs/src/cqrs/exception/stream_deleted_exception.dart';
import 'package:id_generator/id_generator.dart';
import 'package:time_provider/time_provider.dart';

part 'command_stream.dart';

class CommandContextBlob implements CommandContextBlobApi {
  final BlobStore _blobStore;
  final IdGenerator _idGenerator;
  final Function(String blobId) _addBlob;
  final Function(String blobId) _deleteBlob;

  new(this._blobStore, this._idGenerator, this._addBlob, this._deleteBlob);

  @override
  Future<String> save(Uint8List data) async {
    final blobId = _idGenerator.generateId();
    await _blobStore.save(blobId, data);
    _addBlob(blobId);
    return blobId;
  }

  @override
  Future<Uint8List?> read(String blobId) async {
    return await _blobStore.get(blobId);
  }

  @override
  void delete(String blobId) {
    _deleteBlob(blobId);
  }
}

/// Collects a command's events, stream locks, and dependencies.
class CommandContext implements CommandContextApi {
  final EventStore _eventStore;
  final BlobStore? _blobStore;
  final String _actor;
  final StreamReader _streamReader;
  final EventRegistry _eventRegistry;
  final TimeProvider _timeProvider;
  final IdGenerator _idGenerator;
  final DateTime _occuredAt;
  final List<EventAppend> _events = [];
  final List<BlobMetadata> _blobs = [];
  final Map<String, _CommandStreamState> _streams = {};
  final CommandDependencyBuilder _dependency = CommandDependencyBuilder();
  bool _finished = false;

  CommandContext({
    required this._eventStore,
    this._blobStore,
    required this._actor,
    required this._streamReader,
    required this._eventRegistry,
    required TimeProvider timeProvider,
    required this._idGenerator,
  }) : _timeProvider = timeProvider,
       _occuredAt = timeProvider.now();

  Iterable<BlobCreated> get createdBlobs => _blobs.whereType<BlobCreated>();

  Iterable<BlobDeleted> get deletedBlobs => _blobs.whereType<BlobDeleted>();

  CommandDependency get dependency => _dependency.finish();

  @override
  CommandContextBlob get blob {
    _ensureOpen();
    if (_blobStore == null) {
      throw BlobNotEnabledException();
    }
    return CommandContextBlob(
      _blobStore,
      _idGenerator,
      (blobId) => _blobs.add(BlobCreated(blobId: blobId)),
      (blobId) => _blobs.add(BlobDeleted(blobId: blobId)),
    );
  }

  @override
  CommandStream<TEvent> stream<TEvent extends Object>(String streamPath) {
    _ensureOpen();
    return CommandStream<TEvent>._(this, streamPath);
  }

  /// Seals this context and snapshots its changes.
  /// Throws [StateError] if acquisition is pending or the context is sealed.
  CommandChanges finish() {
    _ensureOpen();
    _finished = true;
    if (_streams.values.any((state) => state.pending)) {
      throw StateError('Stream acquisition is still pending');
    }

    return CommandChanges(
      actor: _actor,
      dependency: dependency,
      occuredAt: _occuredAt,
      locks: List.unmodifiable(
        _streams.values.map((state) => state.lock).whereType<StreamLock>(),
      ),
      events: List.unmodifiable(_events),
      blobs: List.unmodifiable(_blobs),
    );
  }

  void _ensureOpen() {
    if (_finished) {
      throw StateError('Command context is sealed');
    }
  }

  void _beginAcquisition(String streamPath) {
    _ensureOpen();
    if (_streams.containsKey(streamPath)) {
      throw StateError('Stream already locked: $streamPath');
    }
    _streams[streamPath] = _CommandStreamState();
  }

  void _endAcquisition(String streamPath, StreamLock? lock) {
    if (_finished) return;
    final state = _streams[streamPath]!;
    state.pending = false;
    state.lock = lock;
  }

  Future<void> _lock(String streamPath, Future<int> Function() acquire) async {
    _beginAcquisition(streamPath);
    StreamLock? lock;
    try {
      final version = await acquire();
      _ensureOpen();
      lock = StreamLock(
        streamPath: streamPath,
        originatingStreamVersion: version,
      );
    } finally {
      _endAcquisition(streamPath, lock);
    }
  }

  void _applyCommand(CommandId commandId) {
    _ensureOpen();
    _dependency.apply(commandId);
  }

  void _append(String streamPath, Object event) {
    _ensureOpen();
    final state = _streams[streamPath];
    if (state?.lock == null) {
      throw StateError('Stream not locked: $streamPath');
    }
    if (state!.deletionStaged) throw StreamDeletedException(streamPath);

    final occuredAt = _timeProvider.now();
    final encodedEvent = _eventRegistry.encode(event);
    _events.add(
      EventAppend(
        streamPath: streamPath,
        encodedEvent: encodedEvent,
        occuredAt: occuredAt,
      ),
    );
  }

  void _delete(String streamPath) {
    _ensureOpen();
    final state = _streams[streamPath];
    if (state?.lock == null) {
      throw StateError('Stream not locked: $streamPath');
    }
    if (state!.deletionStaged) throw StreamDeletedException(streamPath);
    _events.add(
      EventAppend(
        streamPath: streamPath,
        encodedEvent: EncodedEvent.streamDeleted(),
        occuredAt: _timeProvider.now(),
      ),
    );
    state.deletionStaged = true;
  }

  @override
  String generateId() {
    _ensureOpen();
    return _idGenerator.generateId();
  }
}

class _CommandStreamState {
  bool pending = true;
  StreamLock? lock;
  bool deletionStaged = false;
}
