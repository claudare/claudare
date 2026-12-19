import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';

/// Defines how a value is written to and read from a binary stream.
abstract interface class BinaryFormatter<T> {
  void encode(T obj, BinaryWriter w);

  T decode(BinaryReader r);
}

/// Converts values to and from byte buffers using binary callbacks.
class BinaryCodec<T> {
  final void Function(T obj, BinaryWriter w) _encode;
  final T Function(BinaryReader r) _decode;

  new({required this._encode, required this._decode});

  /// Uses the callbacks from [formatter].
  factory fromFormatter(BinaryFormatter<T> formatter) {
    return BinaryCodec(encode: formatter.encode, decode: formatter.decode);
  }

  Uint8List toBinary(T obj) {
    return BinaryWriterPool.withWriter((w) {
      _encode(obj, w);
      return w.takeBytes();
    });
  }

  /// Decodes one value from [bytes].
  ///
  /// Throws [FormatException] if bytes remain. Set [ensureAllRead] to false
  /// to allow trailing bytes.
  T fromBinary(Uint8List bytes, {bool ensureAllRead = true}) {
    final reader = BinaryReader(bytes);
    final value = _decode(reader);
    final remaining = reader.availableBytes;
    if (ensureAllRead && remaining > 0) {
      throw FormatException(
        'Unexpected trailing bytes ($remaining)',
        null,
        bytes.length - remaining,
      );
    }

    return value;
  }
}
