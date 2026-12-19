import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  final codec = BinaryCodec<int>(
    encode: (value, writer) => writer.writeUint8(value),
    decode: (reader) => reader.readUint8(),
  );

  test('rejects trailing bytes by default', () {
    final bytes = Uint8List.fromList([42, 0]);

    expect(
      () => codec.fromBinary(bytes),
      throwsA(
        isA<FormatException>().having((error) => error.offset, 'offset', 1),
      ),
    );
  });

  test('allows trailing bytes when full consumption is disabled', () {
    final bytes = Uint8List.fromList([42, 0]);

    expect(codec.fromBinary(bytes, ensureAllRead: false), 42);
  });
}
