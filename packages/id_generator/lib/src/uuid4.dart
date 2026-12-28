import 'dart:math';
import 'dart:typed_data';

import 'package:pro_binary/pro_binary.dart';

typedef Uuid4Factory = Uuid4 Function();

/// A UUID size of 16 bytes, standard version 4 UUIDs.
class Uuid4 implements Comparable<Uuid4> {
  static const uuidLength = 16;

  static final _stringPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  final Uint8List bytes;

  new(Uint8List bytes)
    : bytes = Uint8List.fromList(bytes).asUnmodifiableView() {
    if (this.bytes.length != uuidLength) {
      throw ArgumentError('UuidV4 must be $uuidLength bytes');
    }
  }

  /// A secure and random value of a UuidV4
  factory Uuid4.random() {
    final random = Random.secure();
    final bytes = Uint8List(uuidLength);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = random.nextInt(256);
    }
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return Uuid4(bytes);
  }

  factory Uuid4.staticValue(int value) {
    final bytes = Uint8List(uuidLength);
    // Big-endian bytes make lexicographic ordering match numeric ordering.
    for (var i = bytes.length - 1; i >= 0; i--) {
      bytes[i] = value & 0xff;
      value >>= 8;
    }
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return Uuid4(bytes);
  }

  /// Parses the hyphenated UUID representation with either case of hex digits.
  factory fromString(String value) {
    if (value.length != 36 || !_stringPattern.hasMatch(value)) {
      throw FormatException('Invalid UUID string', value);
    }

    final hex = value.replaceAll('-', '');
    final bytes = Uint8List(uuidLength);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return Uuid4(bytes);
  }

  factory decode(BinaryReader r) {
    return Uuid4(r.readBytes(uuidLength));
  }

  void encode(BinaryWriter w) {
    w.writeBytes(bytes);
  }

  @override
  String toString() {
    final result = StringBuffer();
    for (var i = 0; i < bytes.length; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) result.write('-');
      result.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    }
    return result.toString();
  }

  @override
  int compareTo(Uuid4 other) {
    for (var i = 0; i < uuidLength; i++) {
      final comparison = bytes[i].compareTo(other.bytes[i]);
      if (comparison != 0) return comparison;
    }
    return 0;
  }

  bool operator <(Uuid4 other) => compareTo(other) < 0;

  bool operator <=(Uuid4 other) => compareTo(other) <= 0;

  bool operator >(Uuid4 other) => compareTo(other) > 0;

  bool operator >=(Uuid4 other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Uuid4 && compareTo(other) == 0;

  @override
  int get hashCode => Object.hashAll(bytes);
}
