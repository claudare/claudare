import 'dart:typed_data';

import 'package:sync/sync.dart';
import 'package:test/test.dart';

void main() {
  final codec = BlobReplicationMessageCodec();
  final data = BlobReplicationMessageData(
    blobId: 'é',
    bytes: Uint8List.fromList([0, 127, 128, 255]),
  );
  final messages = <(String, BlobReplicationMessage)>[
    ('request', const BlobReplicationMessageRequest(blobId: 'blob')),
    ('missing', const BlobReplicationMessageMissing(blobId: 'absent')),
  ];

  for (final (label, message) in messages) {
    test('$label preserves its fields through a codec round trip', () {
      final decoded = codec.fromBinary(codec.toBinary(message));
      expect(decoded.runtimeType, message.runtimeType);
      expect(decoded.blobId, message.blobId);
    });
  }

  for (final (label, message) in [
    ('nonempty', data),
    ('empty', BlobReplicationMessageData(blobId: 'empty', bytes: Uint8List(0))),
  ]) {
    test('a $label data payload round trips', () {
      final decoded = codec.fromBinary(
        codec.toBinary(message),
      ) as BlobReplicationMessageData;
      expect(decoded.blobId, message.blobId);
      expect(decoded.bytes, message.bytes);
    });
  }

  test('a data frame carries raw bytes', () {
    expect(codec.toBinary(data), [2, 2, 0xc3, 0xa9, 4, 0, 127, 128, 255]);
  });

  test('an unknown frame type throws FormatException', () {
    expect(
      () => codec.fromBinary(Uint8List.fromList([255, 0])),
      throwsFormatException,
    );
  });

  test('a truncated data frame throws FormatException', () {
    final frame = codec.toBinary(data);

    expect(
      () => codec.fromBinary(Uint8List.sublistView(frame, 0, frame.length - 1)),
      throwsFormatException,
    );
  });

  test('trailing bytes throw FormatException', () {
    final frame = codec.toBinary(data);

    expect(
      () => codec.fromBinary(Uint8List.fromList([...frame, 0])),
      throwsFormatException,
    );
  });
}
