import 'dart:typed_data';

import 'package:id_generator/src/uuid_v4.dart';
import 'package:test/test.dart';

void main() {
  test('round trips UUID bytes through lowercase hyphenated hex', () {
    final uuid = UuidV4(
      Uint8List.fromList([
        0x00,
        0x12,
        0x34,
        0x56,
        0x78,
        0x9a,
        0x4c,
        0xde,
        0x8f,
        0x01,
        0x23,
        0x45,
        0x67,
        0x89,
        0xab,
        0xcd,
      ]),
    );

    final encoded = uuid.toString();

    expect(encoded, '00123456-789a-4cde-8f01-23456789abcd');
    expect(UuidV4.fromString(encoded), uuid);
  });

  test('accepts uppercase hex digits', () {
    final uuid = UuidV4.fromString('00123456-789A-4CDE-8F01-23456789ABCD');

    expect(uuid.toString(), '00123456-789a-4cde-8f01-23456789abcd');
  });

  for (final value in [
    '00123456789a4cde8f0123456789abcd',
    '0012345-6789a-4cde-8f01-23456789abcd',
    '00123456-789a-4cde-8f01-23456789abcg',
  ]) {
    test('rejects malformed UUID string "$value"', () {
      expect(() => UuidV4.fromString(value), throwsFormatException);
    });
  }
}
