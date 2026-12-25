import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';
import 'package:test/test.dart';

void main() {
  for (final (label, values) in [
    ('empty', <String, int>{}),
    ('populated', {'third': 300, 'first': 0, 'second': 2}),
  ]) {
    test('round trips a $label map in iteration order', () {
      final decoded = roundTripEncodeDecode(
        values,
        (w) => w.writeMap(values, (entry) => _writeEntry(w, entry)),
        (r) => r.readMap(_readEntry),
      );

      expect(decoded, values);
      expect(decoded.keys, orderedEquals(values.keys));
    });
  }

  test('duplicate keys use the last value and keep their first position', () {
    const entries = [
      MapEntry('first', 1),
      MapEntry('second', 2),
      MapEntry('first', 3),
    ];
    final expected = Map.fromEntries(entries);
    final writer = BinaryWriter()..writeVarUint(entries.length);
    for (final entry in entries) {
      _writeEntry(writer, entry);
    }

    final decoded = BinaryReader(writer.takeBytes()).readMap(_readEntry);

    expect(decoded, expected);
    expect(decoded.keys, orderedEquals(expected.keys));
  });
}

void _writeEntry(BinaryWriter writer, MapEntry<String, int> entry) {
  writer.writeVarString(entry.key);
  writer.writeVarUint(entry.value);
}

MapEntry<String, int> _readEntry(BinaryReader reader) =>
    MapEntry(reader.readVarString(), reader.readVarUint());
