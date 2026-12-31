import 'dart:async';

import 'package:id_generator/uuid.dart';
import 'package:transport/transport.dart';

/// Creates opposite ends of an identified in-memory connection.
({CandidateConnection first, CandidateConnection second}) createMemoryPeerPair(
  Uuid4 firstId,
  Uuid4 secondId,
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
    first: CandidateConnection(secondId, first.channel),
    second: CandidateConnection(firstId, second.channel),
  );
}
