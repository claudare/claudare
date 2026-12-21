import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';

import '../../replication_session.dart';
import 'command_replication_exception.dart';
import 'command_replication_message.dart';
import 'command_replication_message_codec.dart';

/// Starts command exchanges with at most [inFlight] outstanding commands per peer.
class CommandReplicationFactory implements ReplicationSessionFactory {
  final EventStoreReplication eventStore;
  final Logger logger;
  final int inFlight;

  new({required this.eventStore, required this.logger, this.inFlight = 5}) {
    if (inFlight <= 0) throw ArgumentError.value(inFlight, 'inFlight');
  }

  @override
  String get name => 'commands';

  @override
  void create(ReplicationSessionContext ctx) {
    CommandReplicator(ctx, this);
  }
}

/// Exchanges commands with one peer. Each writer must own a unique actor ID.
class CommandReplicator {
  static final _codec = CommandReplicationMessageCodec();

  final ReplicationSessionContext _ctx;
  final EventStoreReplication _eventStore;
  final int _limit;
  final _queue = Queue<CommandId>();
  final _inFlight = <CommandId>{};
  final _incoming = Queue<StoredCommand>();
  CommandDependency _peerKnowledge = CommandDependency();
  CommandDependency _queueDependency = CommandDependency();
  Future<void>? _initializing;
  Future<void>? _fetching;
  Future<void>? _sending;
  Future<void>? _writing;
  bool _initialFetch = true;
  bool _hasMore = true;
  bool _receiving = false;
  bool _peerSubscribed = false;

  new(this._ctx, CommandReplicationFactory factory)
    : _eventStore = factory.eventStore,
      _limit = factory.inFlight {
    _ctx.listen(_onData);
    if (_ctx.closed) return;
    final changes = _eventStore.commandChanges.listen((change) {
      unawaited(
        _ctx.guard(() {
          _send(CommandReplicationMessageCommandAdvanced(change.commandId));
          _hasMore = true;
          _pump();
        }),
      );
    }, onError: _ctx.failure);
    _ctx.onClose(() async {
      _queue.clear();
      _inFlight.clear();
      _incoming.clear();
      // Let active store calls finish even if cancellation fails.
      await Future.wait([
        Future<void>.sync(changes.cancel),
        ?_initializing,
        ?_fetching,
        ?_sending,
        ?_writing,
      ]);
    });
    changes.pause();
    _initializing = _ctx.guard(() async {
      final state = await _eventStore.getState();
      if (_ctx.closed) return;
      _receiving = true;
      _send(CommandReplicationMessageDependency(state.logVersion));
      if (_ctx.closed) return;
      changes.resume();
      _pump();
      factory.logger.debug(
        'Subscribed to peer commands at local log position '
        '${state.lastCommandLogPosition}',
      );
    });
  }

  void _onData(Uint8List data) {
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
  }

  bool _known(CommandId id) => _peerKnowledge.value(id.actor) >= id.sequence;

  bool get _canSend => _queue.isNotEmpty && _inFlight.length < _limit;

  void _pump() {
    if (_ctx.closed || !_receiving) return;
    if (_incoming.isNotEmpty) {
      _writing ??= _ctx.guard(_write).whenComplete(() {
        _writing = null;
        _pump();
      });
    }
    if (!_peerSubscribed) return;
    _prefetch();
    if (_canSend) {
      _sending ??= _ctx.guard(_transmit).whenComplete(() {
        _sending = null;
        _pump();
      });
    }
  }

  void _prefetch() {
    if (_hasMore && _queue.length <= _limit) {
      _fetching ??= _ctx.guard(_fetch).whenComplete(() {
        _fetching = null;
        _pump();
      });
    }
  }

  Future<void> _write() async {
    while (!_ctx.closed && _incoming.isNotEmpty) {
      await _eventStore.addStoredCommand(_incoming.removeFirst());
    }
  }

  Future<void> _fetch() async {
    final count = _initialFetch ? _limit * 10 : _limit;
    _initialFetch = false;
    // A commit during the read sets this again, even for a short batch.
    _hasMore = false;
    final ids = await _eventStore.getNextCommandIds(_queueDependency, count);
    if (_ctx.closed) return;
    if (ids.length == count) _hasMore = true;
    for (final id in ids) {
      _queueDependency = _queueDependency.mergeVector(id);
      if (!_known(id)) _queue.add(id);
    }
  }

  Future<void> _transmit() async {
    while (!_ctx.closed && _canSend) {
      final id = _queue.removeFirst();
      _prefetch();
      final command = await _eventStore.getStoredCommand(id);
      if (_ctx.closed) return;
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
      _ctx.send(_codec.toBinary(message));
}
