import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

/// A client-to-client record carried unchanged by the proxy.
sealed class DirectMessage {
  static const _resetRequest = 0;
  static const _resetReply = 1;
  static const _close = 2;
  static const _data = 3;

  static final codec = BinaryCodec<DirectMessage>(
    encode: (message, w) {
      switch (message) {
        case DirectMessageReset.request:
          w.writeUint8(_resetRequest);
        case DirectMessageReset.reply:
          w.writeUint8(_resetReply);
        case DirectMessageClose():
          w.writeUint8(_close);
        case DirectMessageData(:final data):
          w.writeUint8(_data);
          w.writeBytes(data);
      }
    },
    decode: (r) {
      try {
        return switch (r.readUint8()) {
          _resetRequest => DirectMessageReset.request,
          _resetReply => DirectMessageReset.reply,
          _close => const DirectMessageClose(),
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

/// Marks the boundary between consecutive uses of a peer's ordered stream.
/// Each side sends exactly one reset. Crossed requests count as replies.
/// The distinction lets peers agree on who initiates identification.
enum DirectMessageReset implements DirectMessage { request, reply }

/// Ends the current channel without requesting a replacement.
class DirectMessageClose extends DirectMessage {
  const new();
}

/// One complete record on an established virtual connection.
class DirectMessageData extends DirectMessage {
  final Uint8List data;

  const new({required this.data});
}
