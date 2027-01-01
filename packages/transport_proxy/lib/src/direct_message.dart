import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

/// A client-to-client record carried unchanged by the proxy.
sealed class DirectMessage {
  static const _dial = 0;
  static const _accept = 1;
  static const _close = 2;
  static const _data = 3;

  static final codec = BinaryCodec<DirectMessage>(
    encode: (message, w) {
      switch (message) {
        case DirectMessageDial(:final dialId):
          w.writeUint8(_dial);
          w.writeVarUint(dialId);
        case DirectMessageAccept(:final dialId):
          w.writeUint8(_accept);
          w.writeVarUint(dialId);
        case DirectMessageClose(:final dialId):
          w.writeUint8(_close);
          w.writeVarUint(dialId);
        case DirectMessageData(:final data):
          w.writeUint8(_data);
          w.writeBytes(data);
      }
    },
    decode: (r) {
      try {
        return switch (r.readUint8()) {
          _dial => DirectMessageDial(dialId: r.readVarUint()),
          _accept => DirectMessageAccept(dialId: r.readVarUint()),
          _close => DirectMessageClose(dialId: r.readVarUint()),
          _data => DirectMessageData(data: r.readBytes(r.availableBytes)),
          _ => throw const FormatException('Unknown direct message'),
        };
      } on RangeError {
        throw const FormatException('Invalid direct message');
      }
    },
  );

  const new();
}

/// Requests a virtual connection using the next ID for this socket pair.
class DirectMessageDial extends DirectMessage {
  final int dialId;

  const new({required this.dialId});
}

/// Confirms a requested virtual connection.
class DirectMessageAccept extends DirectMessage {
  final int dialId;

  const new({required this.dialId});
}

/// Declines or terminates a virtual connection.
class DirectMessageClose extends DirectMessage {
  final int dialId;

  const new({required this.dialId});
}

/// One complete record on an established virtual connection.
class DirectMessageData extends DirectMessage {
  final Uint8List data;

  const new({required this.data});
}
