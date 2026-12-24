import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

const _keepalive = 0;
const _data = 1;
const _handshake = 2;

sealed class ConnectivityMessage {
  static final codec = BinaryCodec<ConnectivityMessage>(
    encode: (m, w) {
      switch (m) {
        case ConnectivityMessageKeepalive():
          w.writeUint8(_keepalive);
        case ConnectivityMessageData(:final data):
          w.writeUint8(_data);
          w.writeVarBytes(data);
        case ConnectivityMessageHandshake(:final key):
          w.writeUint8(_handshake);
          key.encode(w);
      }
    },
    decode: (r) {
      final type = r.readUint8();
      return switch (type) {
        _keepalive => ConnectivityMessageKeepalive(),
        _handshake => ConnectivityMessageHandshake(key: PublicKey.decode(r)),
        _data => ConnectivityMessageData(data: r.readVarBytes()),
        _ => throw const FormatException('Invalid message type'),
      };
    },
  );

  const new();
}

class ConnectivityMessageKeepalive extends ConnectivityMessage {
  const new();
}

class ConnectivityMessageData extends ConnectivityMessage {
  final Uint8List data;

  const new({required this.data});
}

class ConnectivityMessageHandshake extends ConnectivityMessage {
  final PublicKey key;

  const new({required this.key});
}
