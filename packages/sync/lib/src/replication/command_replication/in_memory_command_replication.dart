import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:sync/sync.dart';

/// Connects two [CommandReplicator]s through an asynchronous in-memory channel.
class InMemoryCommandReplication {
  final ReplicationSessionContext<CommandReplicationMessage> peer1;
  final ReplicationSessionContext<CommandReplicationMessage> peer2;

  /// Completes when both peers stop, surfacing either peer's failure.
  final Future<void> done;

  factory InMemoryCommandReplication({
    required EventStoreReplication store1,
    required EventStoreReplication store2,
    required Logger logger,
  }) {
    final channel = StreamChannelController<Uint8List>();
    final first = ReplicationSessionContext(
      peer: PublicKey.staticValue(2),
      channel: channel.local,
      factory: CommandReplicationFactory(eventStore: store1, logger: logger),
    );
    final second = ReplicationSessionContext(
      peer: PublicKey.staticValue(1),
      channel: channel.foreign,
      factory: CommandReplicationFactory(eventStore: store2, logger: logger),
    );
    first.start();
    second.start();
    return InMemoryCommandReplication._(first, second);
  }

  InMemoryCommandReplication._(this.peer1, this.peer2)
    : done = Future.wait([peer1.done, peer2.done]).then<void>((_) {});

  /// Stops both peers. Await [done] for cleanup.
  void close() {
    peer1.close();
    peer2.close();
  }
}
