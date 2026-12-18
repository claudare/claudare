import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';

/// Each writer must own a unique actor ID. Observe [run] for session failures
/// and use [close] to stop. A replicator cannot be restarted.
class CommandReplicator {
  static const _codec = CommandReplicationMessageCodec();

  final StreamChannel<Uint8List> _channel;
  final EventStoreReplication _eventStore;
  final Logger _logger;
  final Completer<void> _done = Completer<void>();

  StreamSubscription<Uint8List>? _data;
  StreamSubscription<CommandChange>? _changes;
  Future<void> _work = Future<void>.value();
  Future<void>? _closing;
  CommandDependency _peerKnowledge = CommandDependency();
  CommandId? _pending;
  bool _started = false;
  bool _closed = false;
  bool _receiving = false;
  bool _peerSubscribed = false;
  Object? _failure;
  StackTrace? _failureStack;

  CommandReplicator({
    required this._channel,
    required this._eventStore,
    required this._logger,
  });

  /// Starts once and completes on closure, or fails with the original error.
  /// Set [receive] to false to send no subscription and accept no commands.
  Future<void> run({bool receive = true}) {
    if (_started) {
      throw StateError('CommandReplicator has already been started');
    }
    _started = true;
    try {
      unawaited(
        _channel.sink.done.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) =>
              _fail(error, stack, 'writing to the peer'),
        ),
      );
      _changes = _eventStore.commandChanges.listen(
        (_) => _enqueue('sending a store change', _sendNext),
        onError: (Object error, StackTrace stack) =>
            _fail(error, stack, 'observing store changes'),
      );
      _enqueue('subscribing to remote commands', () async {
        if (!receive) return;
        final state = await _eventStore.getState();
        if (_closed) return;
        _receiving = true;
        _send(CommandReplicationMessageDependency(state.logVersion));
        _logger.debug(
          'Subscribed to peer commands at local log position '
          '${state.lastCommandLogPosition}',
        );
      });
      _data = _channel.stream.listen(
        _onData,
        onError: (Object error, StackTrace stack) =>
            _fail(error, stack, 'reading a peer message'),
        onDone: () => unawaited(close()),
      );
    } catch (error, stackTrace) {
      _fail(error, stackTrace);
    }
    return _done.future;
  }

  /// Stops both directions and releases subscriptions and pending ACK state.
  /// Session failures are reported through [run]. Active store calls finish.
  Future<void> close() {
    if (!_started) throw StateError('CommandReplicator has not been started');
    _closed = true;
    _pending = null;
    return _closing ??= Future<void>.microtask(_cleanup);
  }

  void _enqueue(String operation, Future<void> Function() action) {
    if (_closed) return;
    _work = _work.then((_) async {
      if (_closed) return;
      try {
        await action();
      } catch (error, stackTrace) {
        _fail(error, stackTrace, operation);
      }
    });
  }

  void _onData(Uint8List data) {
    if (_closed) return;
    final CommandReplicationMessage message;
    try {
      message = _codec.decode(data);
    } catch (error, stackTrace) {
      _fail(error, stackTrace, 'reading a peer message');
      return;
    }
    if (message is CommandReplicationMessageCommand && !_receiving) {
      _fail(
        const CommandReplicationException(
          'Command received without subscription',
        ),
        StackTrace.current,
      );
      return;
    }
    if (message is CommandReplicationMessageCommandAck &&
        _pending != message.commandId) {
      _fail(
        const CommandReplicationException('Unexpected command ACK'),
        StackTrace.current,
      );
      return;
    }
    _enqueue('processing ${message.runtimeType}', () => _receive(message));
  }

  Future<void> _receive(CommandReplicationMessage message) async {
    switch (message) {
      case CommandReplicationMessageDependency(:final version):
        if (_peerSubscribed) {
          throw const CommandReplicationException('Repeated subscription');
        }
        _merge(version);
        _peerSubscribed = true;
        _logger.debug(
          'Peer subscribed to commands with history for '
          '${version.values.length} actors',
        );
      case CommandReplicationMessageCommand(:final command):
        // Record knowledge before saving can publish a store change.
        _merge(command.dependency);
        _remember(command.commandId);
        if (!await _eventStore.addStoredCommand(command)) {
          if (_closed) return;
          final stored = await _eventStore.getStoredCommand(command.commandId);
          if (stored == null) {
            throw const CommandReplicationException(
              'Command sequence or dependencies are ahead of local history',
            );
          }
          if (jsonEncode(stored.toJson()) != jsonEncode(command.toJson())) {
            throw const CommandReplicationException(
              'Command ID conflicts with different stored content',
            );
          }
          _logger.debug('Acknowledging an already committed command');
        }
        if (_closed) return;
        _send(CommandReplicationMessageCommandAck(command.commandId));
      case CommandReplicationMessageCommandAck(:final commandId):
        if (_pending != commandId) {
          throw const CommandReplicationException('Unexpected command ACK');
        }
        _remember(commandId);
        _pending = null;
    }
    await _sendNext();
  }

  Future<void> _sendNext() async {
    if (_closed || !_peerSubscribed || _pending != null) return;
    final ids = await _eventStore.getNextCommandIds(_peerKnowledge, 1);
    if (_closed || ids.isEmpty) return;
    final command = await _eventStore.getStoredCommand(ids.single);
    if (_closed) return;
    if (command == null) {
      throw const CommandReplicationException(
        'Selected command is absent from the store',
      );
    }
    _pending = command.commandId;
    _send(CommandReplicationMessageCommand(command));
  }

  void _send(CommandReplicationMessage message) =>
      _channel.sink.add(_codec.encode(message));

  void _remember(CommandId id) =>
      _merge(CommandDependency({id.actor: id.sequence}));

  void _merge(CommandDependency dependency) {
    final values = Map<String, int>.of(_peerKnowledge.values);
    for (final entry in dependency.values.entries) {
      if (entry.value > (values[entry.key] ?? 0)) {
        values[entry.key] = entry.value;
      }
    }
    _peerKnowledge = CommandDependency(values);
  }

  void _recordFailure(Object error, StackTrace stackTrace, String operation) {
    if (_failure != null) return;
    _failure = error;
    _failureStack = stackTrace;
    final reason = switch (error) {
      CommandReplicationException(:final message) => message,
      EventStoreException(:final cause) =>
        'event store failure (${cause.runtimeType})',
      _ => error.runtimeType.toString(),
    };
    _logger.error(
      'Command replication failed while $operation: $reason',
      null,
      stackTrace,
    );
  }

  void _fail(
    Object error,
    StackTrace stackTrace, [
    String operation = 'exchanging command messages',
  ]) {
    if (_done.isCompleted) return;
    _recordFailure(error, stackTrace, operation);
    unawaited(close());
  }

  Future<void> _cleanup() async {
    // Start every cleanup operation even if another one fails.
    await Future.wait([
      _cleanupOperation(() => _channel.sink.close()),
      _cleanupOperation(() async => _data?.cancel()),
      _cleanupOperation(() async => _changes?.cancel()),
    ]);
    await _work;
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
    } catch (error, stackTrace) {
      _recordFailure(error, stackTrace, 'closing the session');
    }
  }
}
