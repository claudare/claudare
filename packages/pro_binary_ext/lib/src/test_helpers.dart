import 'package:pro_binary/pro_binary.dart';

/// A test helper that encodes and decodes the object
T roundTripEncodeDecode<T>(
  T obj,
  void Function(BinaryWriter w) encode,
  T Function(BinaryReader r) decode,
) {
  final w = BinaryWriter();
  encode(w);
  final bytes = w.takeBytes();
  final r = BinaryReader(bytes);
  final out = decode(r);
  if (r.availableBytes > 0) {
    throw StateError(
      'Not all bytes were read during decoding.'
      '${r.availableBytes} remaining',
    );
  }

  return out;
}
