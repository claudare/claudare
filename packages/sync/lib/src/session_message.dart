import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

const _start = 0;
const _startAck = 1;
const _data = 2;
const _close = 3;

/// A session number belongs to one protocol on one peer connection.
sealed class SessionMessage {
  final String protocol;
  final int number;

  const SessionMessage(this.protocol, this.number);

  static final codec = BinaryCodec<SessionMessage>(
    encode: (message, writer) => message.encode(writer),
    decode: SessionMessage.decode,
  );

  void encode(BinaryWriter writer) {
    writer.writeUint8(switch (this) {
      SessionMessageStart() => _start,
      SessionMessageStartAck() => _startAck,
      SessionMessageData() => _data,
      SessionMessageClose() => _close,
    });
    writer.writeVarString(protocol);
    writer.writeVarUint(number);
    if (this case SessionMessageData(:final data)) writer.writeVarBytes(data);
    if (this case SessionMessageClose(:final reason)) {
      writer.writeUint8(switch (reason) {
        SessionCloseReason.closed => 0,
        SessionCloseReason.unsupported => 1,
      });
    }
  }

  factory SessionMessage.decode(BinaryReader reader) {
    try {
      final type = reader.readUint8();
      final protocol = reader.readVarString();
      final number = reader.readVarUint();
      if (protocol.trim().isEmpty || number <= 0) {
        throw const FormatException('Invalid protocol or session number');
      }
      return switch (type) {
        _start => SessionMessageStart(protocol, number),
        _startAck => SessionMessageStartAck(protocol, number),
        _data => SessionMessageData(protocol, number, reader.readVarBytes()),
        _close => SessionMessageClose(
          protocol,
          number,
          reason: switch (reader.readUint8()) {
            0 => SessionCloseReason.closed,
            1 => SessionCloseReason.unsupported,
            _ => throw const FormatException('Invalid session close reason'),
          },
        ),
        _ => throw const FormatException('Unknown session message'),
      };
    } on RangeError catch (_, stack) {
      Error.throwWithStackTrace(
        const FormatException('Invalid session frame'),
        stack,
      );
    }
  }
}

class SessionMessageStart extends SessionMessage {
  const SessionMessageStart(super.protocol, super.number);
}

class SessionMessageStartAck extends SessionMessage {
  const SessionMessageStartAck(super.protocol, super.number);
}

class SessionMessageData extends SessionMessage {
  final Uint8List data;

  const SessionMessageData(super.protocol, super.number, this.data);
}

enum SessionCloseReason { closed, unsupported }

class SessionMessageClose extends SessionMessage {
  final SessionCloseReason reason;

  const SessionMessageClose(
    super.protocol,
    super.number, {
    this.reason = SessionCloseReason.closed,
  });
}
