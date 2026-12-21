import 'dart:convert';
import 'dart:typed_data';

import 'package:common/common.dart';
import 'package:peering/peering.dart';

/// A message exchanged by the peering protocol.
sealed class PeeringReplicationMessage {}

/// A complete peering snapshot.
final class PeeringReplicationMessageState extends PeeringReplicationMessage {
  final PeeringState state;

  PeeringReplicationMessageState(this.state);
}

/// Encodes and decodes peering messages as UTF-8 JSON.
class PeeringReplicationMessageCodec {
  const PeeringReplicationMessageCodec();

  Uint8List encode(PeeringReplicationMessage message) => switch (message) {
    PeeringReplicationMessageState(:final state) => JsonConverter.encode({
      'type': 'state',
      'state': base64Encode(state.toBytes()),
    }),
  };

  PeeringReplicationMessage decode(Uint8List bytes) =>
      switch (JsonConverter.decode<Object?>(bytes)) {
        {'type': 'state', 'state': final String snapshot} =>
          PeeringReplicationMessageState(
            PeeringState.fromBytes(base64Decode(snapshot)),
          ),
        _ => throw const FormatException('Invalid peering replication message'),
      };
}
