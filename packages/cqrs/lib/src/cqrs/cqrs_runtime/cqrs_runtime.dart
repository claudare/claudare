import 'dart:async';
import 'dart:typed_data';

import 'package:cqrs/src/cqrs/blob_store/blob_store.dart';
import 'package:cqrs/src/cqrs/command/command.dart';
import 'package:cqrs/src/cqrs/command/command_executor.dart';
import 'package:cqrs/src/cqrs/cqrs_runtime/log_player.dart';
import 'package:cqrs/src/cqrs/event/event_registry.dart';
import 'package:cqrs/src/cqrs/event_store/event_store.dart';
import 'package:cqrs/src/cqrs/exception/blob_not_enabled_exception.dart';
import 'package:cqrs/src/cqrs/projection.dart';
import 'package:id_generator/id_generator.dart';
import 'package:time_provider/time_provider.dart';

/// Coordinates durable command execution and projection delivery.
class CqrsRuntime {
  final EventStore _eventStore;
  final BlobStore? _blobStore;
  final String _actor;
  final TimeProvider _timeProvider;
  final IdGenerator _idGenerator;
  final EventRegistry _eventRegistry = EventRegistry();
  final LogPlayer _logPlayer;

  late final CommandExecutor _commandExecutor;

  CqrsRuntime({
    required this._eventStore,
    this._blobStore,
    required this._actor,
    required this._timeProvider,
    required this._idGenerator,
  }) : _logPlayer = LogPlayer(_eventStore) {
    _commandExecutor = CommandExecutor(
      eventStore: _eventStore,
      blobStore: _blobStore,
      actor: _actor,
      streamReader: _logPlayer.streamReader,
      timeProvider: _timeProvider,
      idGenerator: _idGenerator,
      eventRegistry: _eventRegistry,
    );
  }

  String get actor => _actor;

  EventRegistry get eventRegistry => _eventRegistry;

  Future<Uint8List?> readBlob(String blobId) {
    if (_blobStore == null) throw BlobNotEnabledException();
    return _blobStore.get(blobId);
  }

  Future<void> execute(Command command) {
    return _commandExecutor.execute(command);
  }

  /// Creates an unstarted live projection using this runtime's event store.
  LiveProjection<TModel, TEvent> liveProjection<
    TModel extends Object,
    TEvent extends Object
  >(Projection<TModel, TEvent> projection) {
    return LiveProjection(
      projection,
      logPlayer: _logPlayer,
      eventRegistry: _eventRegistry,
    );
  }

  Future<TModel> resolveProjection<
    TModel extends Object,
    TEvent extends Object
  >(Projection<TModel, TEvent> projection) {
    final resolver = ProjectionResolver(
      logPlayer: _logPlayer,
      eventRegistry: _eventRegistry,
    );
    return resolver.resolve(projection);
  }
}
