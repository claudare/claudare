import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

const _keepalive = 0;
const _data = 1;

sealed class ConnectivityMessage {
  static final codec = BinaryCodec<ConnectivityMessage>(
    encode: (m, w) {
      switch (m) {
        case ConnectivityMessageKeepalive():
          w.writeUint8(_keepalive);
        case ConnectivityMessageData(:final data):
          w.writeUint8(_data);
          w.writeVarBytes(data);
      }
    },
    decode: (r) {
      final type = r.readUint8();
      return switch (type) {
        _keepalive => ConnectivityMessageKeepalive(),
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
