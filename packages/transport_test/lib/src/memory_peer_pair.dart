import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:transport/transport.dart';

/// Creates opposite ends of an identified in-memory connection.
({CandidateConnection first, CandidateConnection second}) createMemoryPeerPair(
  Uuid4 firstId,
  Uuid4 secondId,
) {
  final channel = StreamChannelController<Uint8List>();
  return (
    first: CandidateConnection(secondId, channel.local),
    second: CandidateConnection(firstId, channel.foreign),
  );
}
