import 'dart:convert';
import 'dart:typed_data';

import 'package:sync/src/multiplexer/multiplex_message.dart';
import 'package:test/test.dart';

void main() {
  final codec = MultiplexMessage.codec;

  for (final name in ['', ' \t\n']) {
    test('constructors reject blank protocol ${jsonEncode(name)}', () {
      expect(
        () => MultiplexMessageData(
          protocol: name,
          generation: 0,
          data: Uint8List(0),
        ),
        throwsArgumentError,
      );
      expect(
        () => MultiplexMessageReset(protocol: name, generation: 0),
        throwsArgumentError,
      );
    });
  }

  for (final protocol in ['commands', 'custom.protocol']) {
    for (final message in <MultiplexMessage>[
      MultiplexMessageData(
        protocol: protocol,
        generation: 0,
        data: Uint8List.fromList([0, 128, 255]),
      ),
      MultiplexMessageReset(protocol: protocol, generation: 300),
    ]) {
      test('${jsonEncode(protocol)} ${message.runtimeType} round trip', () {
        final decoded = codec.fromBinary(codec.toBinary(message));
        expect(decoded.runtimeType, message.runtimeType);
        expect(decoded.protocol, message.protocol);
        expect(decoded.generation, message.generation);
        if (message case MultiplexMessageData(:final data)) {
          expect((decoded as MultiplexMessageData).data, data);
        }
      });
    }
  }

  for (final (description, bytes) in <(String, List<int>)>[
    ('unknown type', [0xff, 1, 0x61, 0]),
    ('blank protocol', [2, 0, 0]),
    ('invalid UTF-8 protocol', [2, 1, 0xff, 0]),
    ('negative generation', [2, 1, 0x61, ...List.filled(9, 0xff), 1]),
    ('trailing bytes', [2, 1, 0x61, 0, 0xff]),
  ]) {
    test('$description throws FormatException', () {
      expect(
        () => codec.fromBinary(Uint8List.fromList(bytes)),
        throwsFormatException,
      );
    });
  }
}
