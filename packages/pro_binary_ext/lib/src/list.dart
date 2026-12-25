import 'package:pro_binary/pro_binary.dart';

extension BinaryReaderList on BinaryReader {
  /// Reads a list of elements.
  /// Under the hood uses VarUint element count, then reads each element with
  /// [readElement].
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  List<T> readList<T>(T Function(BinaryReader r) readElement) {
    final length = readVarUint();
    return List.generate(length, (_) => readElement(this));
  }
}

extension BinaryWriterList on BinaryWriter {
  /// Writes a list of elements.
  /// Under the hood uses VarUint element count, then writes each element with
  /// [writeElement].
  @pragma('vm:prefer-inline')
  @pragma('dart2js:tryInline')
  void writeList<T>(List<T> elements, void Function(T elem) writeElement) {
    writeVarUint(elements.length);
    for (final element in elements) {
      writeElement(element);
    }
  }
}
