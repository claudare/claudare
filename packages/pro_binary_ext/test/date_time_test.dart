import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  for (final (label, milliseconds) in [
    ('negative', -42),
    ('zero', 0),
    ('positive', 42),
  ]) {
    test('round trips a $label epoch millisecond value', () {
      final expected = DateTime.fromMillisecondsSinceEpoch(milliseconds);

      final decoded = roundTripEncodeDecode(
        expected,
        (w) => w.writeDateTime(expected),
        (r) => r.readDateTime(),
      );

      expect(decoded, expected);
    });
  }
}
