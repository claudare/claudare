import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';

/// Each writer must own a unique actor ID. Observe [run] for session failures
/// and use [close] to stop. A replicator cannot be restarted.
class CommandReplicator {
  static final _codec = CommandReplicationMessageCodec();

  final StreamChannel<Uint8List> _channel;
  final EventStoreReplication _eventStore;
  final Logger _logger;
  final int _limit;
  final Completer<void> _done = Completer<void>();

  StreamSubscription<Uint8List>? _data;
  StreamSubscription<CommandChange>? _changes;
  final _queue = Queue<CommandId>();
  final _inFlight = <CommandId>{};
  final _incoming = Queue<StoredCommand>();
  CommandDependency _peerKnowledge = CommandDependency();
  CommandDependency _queueDependency = CommandDependency();
  Future<void>? _closing;
  Future<void>? _initializing;
  Future<void>? _fetching;
  Future<void>? _sending;
  Future<void>? _writing;
  bool _initialFetch = true;
  bool _hasMore = true;
  bool _started = false;
  bool _closed = false;
  bool _receiving = false;
  bool _peerSubscribed = false;
  Object? _failure;
  StackTrace? _failureStack;

  /// Limits outstanding commands to [inFlight].
  CommandReplicator({
    required this._channel,
    required this._eventStore,
    required this._logger,
    int inFlight = 5,
  }) : _limit = inFlight {
    if (inFlight <= 0) throw ArgumentError.value(inFlight, 'inFlight');
  }

  /// Starts once and completes on closure, or fails with the original error.
  Future<void> run() {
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
        (change) {
          if (_closed) return;
          try {
            _send(CommandReplicationMessageCommandAdvanced(change.commandId));
            _hasMore = true;
            _pump();
          } catch (error, stack) {
            _fail(error, stack, 'sending a store change');
          }
        },
        onError: (Object error, StackTrace stack) =>
            _fail(error, stack, 'observing store changes'),
      );
      _changes!.pause();
      _initializing = _guard('subscribing to remote commands', () async {
        final state = await _eventStore.getState();
        if (_closed) return;
        _receiving = true;
        _send(CommandReplicationMessageDependency(state.logVersion));
        _changes!.resume();
        _pump();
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

  /// Stops both directions and releases subscriptions and queued work.
  /// Session failures are reported through [run]. Active store calls finish.
  Future<void> close() {
    if (!_started) throw StateError('CommandReplicator has not been started');
    _closed = true;
    _queue.clear();
    _inFlight.clear();
    _incoming.clear();
    return _closing ??= Future<void>.microtask(_cleanup);
  }

  Future<void> _guard(String operation, Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stack) {
      _fail(error, stack, operation);
    }
  }

  void _onData(Uint8List data) {
    if (_closed) return;
    try {
      switch (_codec.fromBinary(data)) {
        case CommandReplicationMessageDependency(:final version):
          if (_peerSubscribed) {
            throw const CommandReplicationException('Repeated subscription');
          }
          _peerSubscribed = true;
          _peerKnowledge = _peerKnowledge.merge(version);
        case CommandReplicationMessageCommand(:final command):
          if (!_receiving) {
            throw const CommandReplicationException(
              'Command received without subscription',
            );
          }
          _peerKnowledge = _peerKnowledge.mergeVector(command.commandId);
          _incoming.add(command);
        case CommandReplicationMessageCommandAdvanced(:final commandId):
          _peerKnowledge = _peerKnowledge.mergeVector(commandId);
      }
      _queueDependency = _queueDependency.merge(_peerKnowledge);
      _queue.removeWhere(_known);
      _inFlight.removeWhere(_known);
      _pump();
    } catch (error, stack) {
      _fail(error, stack, 'reading a peer message');
    }
  }

  bool _known(CommandId id) => _peerKnowledge.value(id.actor) >= id.sequence;

  bool get _canSend => _queue.isNotEmpty && _inFlight.length < _limit;

  void _pump() {
    if (_closed || !_receiving) return;
    if (_incoming.isNotEmpty) {
      _writing ??= _guard('saving commands', _write).whenComplete(() {
        _writing = null;
        _pump();
      });
    }
    if (!_peerSubscribed) return;
    _prefetch();
    if (_canSend) {
      _sending ??= _guard('sending commands', _transmit).whenComplete(() {
        _sending = null;
        _pump();
      });
    }
  }

  void _prefetch() {
    if (_hasMore && _queue.length <= _limit) {
      _fetching ??= _guard('fetching command IDs', _fetch).whenComplete(() {
        _fetching = null;
        _pump();
      });
    }
  }

  Future<void> _write() async {
    while (!_closed && _incoming.isNotEmpty) {
      await _eventStore.addStoredCommand(_incoming.removeFirst());
    }
  }

  Future<void> _fetch() async {
    final count = _initialFetch ? _limit * 10 : _limit;
    _initialFetch = false;
    // A commit during the read sets this again, even for a short batch.
    _hasMore = false;
    final ids = await _eventStore.getNextCommandIds(_queueDependency, count);
    if (_closed) return;
    if (ids.length == count) _hasMore = true;
    for (final id in ids) {
      _queueDependency = _queueDependency.mergeVector(id);
      if (!_known(id)) _queue.add(id);
    }
  }

  Future<void> _transmit() async {
    while (!_closed && _canSend) {
      final id = _queue.removeFirst();
      _prefetch();
      final command = await _eventStore.getStoredCommand(id);
      if (_closed) return;
      if (_known(id)) continue;
      if (command == null) {
        throw const CommandReplicationException(
          'Selected command is absent from the store',
        );
      }
      _inFlight.add(id);
      _send(CommandReplicationMessageCommand(command));
    }
  }

  void _send(CommandReplicationMessage message) =>
      _channel.sink.add(_codec.toBinary(message));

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
    await Future.wait([?_initializing, ?_fetching, ?_sending, ?_writing]);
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
