import 'dart:async';
import 'dart:typed_data';

import 'package:peering/peering.dart';

import '../../replication_session.dart';
import 'peering_replication_message.dart';
import 'peering_replication_message_codec.dart';

/// Starts a snapshot exchange for each admitted peer.
class PeeringReplicationFactory implements ReplicationSessionFactory {
  final Peering peering;

  new(this.peering);

  @override
  String get name => 'peering';

  @override
  void create(ReplicationSessionContext ctx) {
    PeeringReplicationSession(ctx, peering);
  }
}

/// Merges snapshots in order and forwards changes from other sources.
class PeeringReplicationSession {
  final _codec = PeeringReplicationMessageCodec();
  final ReplicationSessionContext _ctx;
  final Peering _peering;

  new(this._ctx, this._peering) {
    _ctx.listen(_receive, sequential: true);
    if (_ctx.closed) return;
    final changes = _peering.changes.listen((source) {
      if (source != _ctx.peer) unawaited(_ctx.guard(_send));
    }, onError: _ctx.failure);
    _ctx.onClose(changes.cancel);
    _send();
  }

  void _send() {
    final message = PeeringReplicationMessage(_peering.getReplicationData());
    _ctx.send(_codec.toBinary(message));
  }

  Future<void> _receive(Uint8List bytes) async {
    switch (_codec.fromBinary(bytes)) {
      case PeeringReplicationMessage(:final state):
        await _peering.mergeReplicationData(state, source: _ctx.peer);
    }
  }
}
