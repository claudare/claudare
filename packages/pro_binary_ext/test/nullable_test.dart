import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  test('round trips null without consuming the next field', () {
    final writer = BinaryWriter();
    writer.writeNullable<int>(null, writer.writeUint8);
    writer.writeUint8(42);
    final reader = BinaryReader(writer.takeBytes());

    expect(reader.readNullable((r) => r.readUint8()), isNull);
    expect(reader.readUint8(), 42);
  });

  test('round trips a present value whose first byte is zero', () {
    final decoded = roundTripEncodeDecode<int?>(
      0,
      (w) => w.writeNullable(0, w.writeUint8),
      (r) => r.readNullable((r) => r.readUint8()),
    );

    expect(decoded, 0);
  });

  test('rejects an invalid presence marker', () {
    final writer = BinaryWriter()..writeUint8(2);
    final reader = BinaryReader(writer.takeBytes());

    expect(
      () => reader.readNullable((r) => r.readUint8()),
      throwsFormatException,
    );
  });
}
