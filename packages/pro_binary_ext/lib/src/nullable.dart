import 'package:pro_binary/pro_binary.dart';

extension BinaryReaderNullable on BinaryReader {
  /// Reads a nullable value prefixed with a presence byte.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  T? readNullable<T>(T Function(BinaryReader r) readValue) {
    return switch (readUint8()) {
      0 => null,
      1 => readValue(this),
      _ => throw const FormatException('Invalid nullable presence marker'),
    };
  }
}

extension BinaryWriterNullable on BinaryWriter {
  /// Writes a presence byte followed by the value if present.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void writeNullable<T>(T? value, void Function(T value) writeValue) {
    if (value == null) {
      writeUint8(0);
      return;
    }
    writeUint8(1);
    writeValue(value);
  }
}
