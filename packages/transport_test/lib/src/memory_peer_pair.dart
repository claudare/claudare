import 'dart:async';

import 'package:id_generator/uuid.dart';
import 'package:transport/transport.dart';

/// Creates an in-memory connection from the first endpoint to [responderId].
({CandidateConnection first, CandidateConnection second}) createMemoryPeerPair(
  Uuid4 responderId,
) {
  late final VirtualChannelController first;
  late final VirtualChannelController second;
  first = VirtualChannelController(
    (data) => scheduleMicrotask(() => second.receive(data)),
    () => scheduleMicrotask(second.close),
  );
  second = VirtualChannelController(
    (data) => scheduleMicrotask(() => first.receive(data)),
    () => scheduleMicrotask(first.close),
  );
  return (
    first: CandidateConnection(first.channel, peerDiscoveryId: responderId),
    second: CandidateConnection(second.channel),
  );
}
