import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

/// A payload or reset for one protocol session on a peer connection.
sealed class MultiplexMessage {
  static final codec = BinaryCodec<MultiplexMessage>(
    encode: (v, w) => v.encode(w),
    decode: MultiplexMessage.decode,
  );

  static const _data = 1;
  static const _reset = 2;

  /// Wire protocol name. Blank names are rejected with [ArgumentError].
  final String protocol;
  final int generation;

  MultiplexMessage({required this.protocol, required this.generation}) {
    if (protocol.trim().isEmpty) {
      throw ArgumentError.value(
        protocol,
        'protocol',
        'Protocol name must not be blank',
      );
    }
  }

  void encode(BinaryWriter w) {
    final type = switch (this) {
      MultiplexMessageData() => _data,
      MultiplexMessageReset() => _reset,
    };
    w.writeUint8(type);
    w.writeVarString(protocol);
    w.writeVarUint(generation);
    if (this case MultiplexMessageData(:final data)) {
      w.writeVarBytes(data);
    }
  }

  /// Rejects malformed messages with [FormatException].
  factory MultiplexMessage.decode(BinaryReader r) {
    try {
      final type = r.readUint8();
      final protocol = r.readVarString();
      final generation = r.readVarUint();
      if (generation < 0) {
        throw const FormatException('Multiplex generation must be positive');
      }
      return switch (type) {
        _data => MultiplexMessageData(
          protocol: protocol,
          generation: generation,
          data: Uint8List.fromList(r.readVarBytes()),
        ),
        _reset => MultiplexMessageReset(
          protocol: protocol,
          generation: generation,
        ),
        _ => throw FormatException('Unknown multiplex message type $type'),
      };
    } on ArgumentError catch (_, stackTrace) {
      Error.throwWithStackTrace(
        const FormatException('Invalid multiplex message'),
        stackTrace,
      );
    }
  }
}

/// Carries bytes for one protocol session.
class MultiplexMessageData extends MultiplexMessage {
  final Uint8List data;

  MultiplexMessageData({
    required super.protocol,
    required super.generation,
    required this.data,
  });
}

/// Starts a new generation of one protocol session.
class MultiplexMessageReset extends MultiplexMessage {
  MultiplexMessageReset({required super.protocol, required super.generation});
}
