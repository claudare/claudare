import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  for (final (label, values) in [
    ('empty', <String>[]),
    ('single-element', ['one']),
    ('multiple-element', ['first', '', 'third', 'first']),
    ('128-element', List.generate(128, (index) => '$index')),
  ]) {
    test('round trips a $label list', () {
      final decoded = roundTripEncodeDecode(
        values,
        (w) => w.writeList(values, (value) => w.writeVarString(value)),
        (r) => r.readList((r) => r.readVarString()),
      );

      expect(decoded, values);
    });
  }

  test('reading a list with a missing element throws RangeError', () {
    final writer = BinaryWriter()..writeVarUint(1);
    final reader = BinaryReader(writer.takeBytes());

    expect(() => reader.readList((r) => r.readVarString()), throwsRangeError);
  });
}
