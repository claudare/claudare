import 'dart:math';
import 'dart:typed_data';

import 'package:base58/base58.dart';
import 'package:pro_binary/pro_binary.dart';

const publicKeyLength = 32;

/// A public key of 256 bits.
/// Stringified length is 32-44 bytes in Base58 encoding.
/// In UI and logs use [toString] to display nicely formatted keys.
class PublicKey implements Comparable<PublicKey> {
  final Uint8List bytes;

  PublicKey(Uint8List bytes)
    : bytes = Uint8List.fromList(bytes).asUnmodifiableView() {
    if (this.bytes.length != publicKeyLength) {
      throw ArgumentError('PublicKey must be $publicKeyLength bytes');
    }
  }

  factory PublicKey.secureRandom() {
    final random = Random.secure();
    final bytes = Uint8List(publicKeyLength);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = random.nextInt(256);
    }
    return PublicKey(bytes);
  }

  factory PublicKey.staticValue(int value) {
    final bytes = Uint8List(publicKeyLength);
    // Big-endian bytes make lexicographic ordering match numeric ordering.
    for (var i = bytes.length - 1; i >= 0; i--) {
      bytes[i] = value & 0xff;
      value >>= 8;
    }
    return PublicKey(bytes);
  }

  @override
  int compareTo(PublicKey other) {
    for (var i = 0; i < publicKeyLength; i++) {
      final comparison = bytes[i].compareTo(other.bytes[i]);
      if (comparison != 0) return comparison;
    }
    return 0;
  }

  bool operator <(PublicKey other) => compareTo(other) < 0;

  bool operator <=(PublicKey other) => compareTo(other) <= 0;

  bool operator >(PublicKey other) => compareTo(other) > 0;

  bool operator >=(PublicKey other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is PublicKey && compareTo(other) == 0;

  @override
  int get hashCode => Object.hashAll(bytes);

  @override
  toString() => base58Encode(bytes);

  factory PublicKey.fromString(String str) => PublicKey(base58Decode(str));

  void encode(BinaryWriter w) {
    w.writeBytes(bytes);
  }

  factory decode(BinaryReader r) => PublicKey(r.readBytes(publicKeyLength));
}
