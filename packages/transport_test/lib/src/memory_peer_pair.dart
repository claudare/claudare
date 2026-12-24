import 'dart:typed_data';

import 'package:stream_channel/stream_channel.dart';
import 'package:transport/transport.dart';

/// Creates opposite ends of an anonymous in-memory connection.
({CandidateConnection first, CandidateConnection second})
createMemoryPeerPair() {
  final channel = StreamChannelController<Uint8List>();
  return (
    first: CandidateConnection(channel.local),
    second: CandidateConnection(channel.foreign),
  );
}
