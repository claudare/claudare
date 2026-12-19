import 'dart:typed_data';

import 'package:cqrs/cqrs.dart';
import 'package:cqrs/cqrs_test_utils.dart';
import 'package:sync/sync.dart';
import 'package:test/test.dart';

void main() {
  final codec = CommandReplicationMessageCodec();

  test('dependency message preserves its causal history', () {
    final message = CommandReplicationMessageDependency(
      CommandDependency({'local': 2, 'remote': 5}),
    );
    final decoded = codec.fromBinary(codec.toBinary(message));

    expect(
      decoded,
      isA<CommandReplicationMessageDependency>().having(
        (message) => message.version,
        'version',
        message.version,
      ),
    );
  });

  test('command message preserves its stored command', () {
    final time = DateTime.utc(2026, 10, 3);
    final command = StoredCommand(
      blobs: const [],
      commandId: const CommandId('local', 2),
      dependency: CommandDependency({'local': 1}),
      occuredAt: time,
      events: [
        StoredCommandEvent(
          streamPath: '/notes/first',
          encodedEvent: EncodedEvent(
            kind: 'created',
            bytes: Uint8List.fromList([0, 127, 128, 255]),
          ),
          occuredAt: time,
        ),
      ],
    );
    final decoded = codec.fromBinary(
      codec.toBinary(CommandReplicationMessageCommand(command)),
    );

    expect(
      decoded,
      isA<CommandReplicationMessageCommand>().having(
        (message) => EventStoreTestUtils.commandFields(message.command),
        'command fields',
        EventStoreTestUtils.commandFields(command),
      ),
    );
  });

  test('advancement message preserves its command ID', () {
    const message = CommandReplicationMessageCommandAdvanced(
      CommandId('local', 2),
    );
    final decoded = codec.fromBinary(codec.toBinary(message));

    expect(
      decoded,
      isA<CommandReplicationMessageCommandAdvanced>().having(
        (message) => message.commandId,
        'commandId',
        message.commandId,
      ),
    );
  });

  test('unknown message tag throws FormatException', () {
    expect(
      () => codec.fromBinary(Uint8List.fromList([255])),
      throwsFormatException,
    );
  });

  test('truncated message throws FormatException', () {
    final bytes = codec.toBinary(
      const CommandReplicationMessageCommandAdvanced(CommandId('local', 2)),
    );

    expect(
      () => codec.fromBinary(Uint8List.sublistView(bytes, 0, bytes.length - 1)),
      throwsFormatException,
    );
  });
}
