import 'package:peering/peering.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

import 'peering_replication_message.dart';

class PeeringReplicationMessageCodec
    extends BinaryCodec<PeeringReplicationMessage> {
  PeeringReplicationMessageCodec()
    : super(
        encode: (message, writer) => message.state.encode(writer),
        decode: (reader) =>
            PeeringReplicationMessage(PeeringState.decode(reader)),
      );
}
