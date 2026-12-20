import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:sync/src/replication_session.dart';

/// Example factory with shared logging and ping configuration.
class EchoReplicationFactory implements ReplicationSessionFactory {
  final Logger logger;
  final String sendValue;

  new(this.logger, this.sendValue);

  @override
  String get name => 'echo';

  @override
  void create(ReplicationSessionContext ctx) {
    EchoReplicator(ctx, logger, sendValue);
  }
}

/// Sends periodic pings and replies once to each incoming ping.
class EchoReplicator {
  final Logger _logger;
  final ReplicationSessionContext _ctx;
  final String _sendValue;

  new(this._ctx, this._logger, this._sendValue) {
    final timer = Timer.periodic(const Duration(seconds: 3), (_) => _ping());
    _ctx.onClose(timer.cancel);
    _ctx.listen(_onData);
    _ping();
  }

  void _ping() {
    _ctx.send(utf8.encode(_sendValue));
    _logger.debug('Sent ping');
  }

  void _onData(Uint8List data) {
    final message = utf8.decode(data);
    if (message == 'fail') throw Exception('Failing on purpose');
    if (message.startsWith('pong ')) return;
    _ctx.send(utf8.encode('pong "$message"'));
    _logger.debug('Replied to ping');
  }
}
