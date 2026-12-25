import 'package:pro_binary/pro_binary.dart';

extension BinaryReaderDateTime on BinaryReader {
  /// Reads [DateTime] from int64 unix epoch milliseconds.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  DateTime readDateTime({bool isUtc = false}) {
    return DateTime.fromMillisecondsSinceEpoch(readInt64(), isUtc: isUtc);
  }
}

extension BinaryWriterDateTime on BinaryWriter {
  /// Writes [DateTime] as int64 unix epoch milliseconds.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void writeDateTime(DateTime value) {
    writeInt64(value.millisecondsSinceEpoch);
  }
}
