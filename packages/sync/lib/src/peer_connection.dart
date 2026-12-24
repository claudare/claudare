import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:stream_channel/stream_channel.dart';

/// A communication channel to an enrolled peer.
class PeerConnection {
  /// The enrolled identity claimed during the key exchange.
  final PublicKey key;
  final StreamChannel<Uint8List> channel;

  new(this.key, this.channel);
}
