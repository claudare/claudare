import 'dart:async';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:sync/src/replication_session.dart';

/// Example factory with shared logging and ping configuration.
class EchoReplicationFactory implements ReplicationSessionFactory<String> {
  final Logger logger;
  final String sendValue;

  @override
  final codec = BinaryCodec<String>(
    encode: (message, writer) => writer.writeVarString(message),
    decode: (reader) => reader.readVarString(),
  );

  new(this.logger, this.sendValue);

  @override
  String get name => 'echo';

  @override
  void create(ctx) {
    EchoReplicator(ctx, logger, sendValue);
  }
}

/// Sends periodic pings and replies once to each incoming ping.
class EchoReplicator {
  final Logger _logger;
  final ReplicationSessionContext<String> _ctx;
  final String _sendValue;

  new(this._ctx, this._logger, this._sendValue) {
    final timer = Timer.periodic(const Duration(seconds: 3), (_) => _ping());
    _ctx.onClose(timer.cancel);
    _ctx.listen(_receive);
    _ping();
  }

  void _ping() {
    _ctx.send(_sendValue);
    _logger.debug('Sent ping');
  }

  void _receive(String message) {
    if (message == 'fail') throw Exception('Failing on purpose');
    if (message.startsWith('pong ')) return;
    _ctx.send('pong "$message"');
    _logger.debug('Replied to ping');
  }
}
