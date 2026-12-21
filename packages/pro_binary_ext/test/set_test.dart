import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  for (final (label, values) in [
    ('an empty set', <String>{}),
    ('a populated set', {'third', '', 'first'}),
  ]) {
    test('round trips $label', () {
      final decoded = roundTripEncodeDecode(
        values,
        (w) => w.writeSet(values, w.writeVarString),
        (r) => r.readSet((r) => r.readVarString()),
      );

      expect(decoded, values);
    });
  }

  test('reading a set collapses duplicate elements', () {
    final writer = BinaryWriter();
    writer.writeList([3, 5, 3], writer.writeVarUint);
    final reader = BinaryReader(writer.takeBytes());

    expect(reader.readSet((r) => r.readVarUint()), {3, 5});
  });
}
