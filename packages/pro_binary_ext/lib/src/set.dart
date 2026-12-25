import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/src/list.dart';

extension BinaryReaderSet on BinaryReader {
  /// Reads a set of elements.
  /// Under the hood uses VarUint element count, then reads each element with
  /// [readElement].
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  Set<T> readSet<T>(T Function(BinaryReader r) readElement) {
    return Set.from(readList(readElement));
  }
}

extension BinaryWriterSet on BinaryWriter {
  /// Writes a set of elements.
  /// Under the hood uses VarUint element count, then writes each element with
  /// [writeElement].
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void writeSet<T>(Set<T> set, void Function(T elem) writeElement) {
    writeList(set.toList(), writeElement);
  }
}
