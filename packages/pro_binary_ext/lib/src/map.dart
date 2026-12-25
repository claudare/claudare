import 'package:pro_binary/pro_binary.dart';

extension BinaryReaderMap on BinaryReader {
  /// Reads a VarUint entry count, then reads each entry with [readEntry].
  /// Repeated keys keep their first position and take their last value.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  Map<K, V> readMap<K, V>(MapEntry<K, V> Function(BinaryReader r) readEntry) {
    final length = readVarUint();
    final map = <K, V>{};
    for (var index = 0; index < length; index++) {
      final entry = readEntry(this);
      map[entry.key] = entry.value;
    }
    return map;
  }
}

extension BinaryWriterMap on BinaryWriter {
  /// Writes a VarUint entry count, then calls [writeEntry] in iteration order.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void writeMap<K, V>(
    Map<K, V> map,
    void Function(MapEntry<K, V> entry) writeEntry,
  ) {
    writeVarUint(map.length);
    for (final entry in map.entries) {
      writeEntry(entry);
    }
  }
}
