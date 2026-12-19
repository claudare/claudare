import 'dart:typed_data';

import 'package:cqrs/cqrs.dart';
import 'package:cqrs/cqrs_test_utils.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:test/test.dart';

void main() {
  test('stored command round trips through binary encoding', () {
    final time = DateTime.utc(2026, 10, 3, 12, 30, 0, 123);
    final eventTimes = [
      time.add(const Duration(milliseconds: 1)),
      time.add(const Duration(milliseconds: 2)),
      time.add(const Duration(milliseconds: 3)),
    ];
    const subMillisecond = Duration(microseconds: 456);
    StoredCommand command(Duration offset) => StoredCommand(
      blobs: const [
        BlobCreated(blobId: 'a'),
        BlobDeleted(blobId: 'b'),
      ],
      commandId: const CommandId('writer/actor', 3),
      dependency: CommandDependency({'writer/actor': 2, 'peer': 4}),
      occuredAt: time.add(offset),
      events: [
        StoredCommandEvent(
          streamPath: 'one',
          encodedEvent: EncodedEvent(
            kind: 'created',
            bytes: Uint8List.fromList([0, 127, 128, 255]),
          ),
          occuredAt: eventTimes[0].add(offset),
        ),
        StoredCommandEvent(
          streamPath: 'two',
          encodedEvent: EncodedEvent.eventErased(),
          occuredAt: eventTimes[1].add(offset),
        ),
        StoredCommandEvent(
          streamPath: 'two',
          encodedEvent: EncodedEvent.streamDeleted(),
          occuredAt: eventTimes[2].add(offset),
        ),
      ],
    );

    final writer = BinaryWriter();
    command(subMillisecond).encode(writer);
    final restored = StoredCommand.decode(BinaryReader(writer.takeBytes()));

    expect(
      EventStoreTestUtils.commandFields(restored),
      EventStoreTestUtils.commandFields(command(Duration.zero)),
    );
    expect(restored.occuredAt, time.toLocal());
    expect(
      restored.events.map((event) => event.occuredAt),
      eventTimes.map((time) => time.toLocal()),
    );
  });

  test('rejects application events on a deleted stream', () {
    expect(
      () => _commandWithEvents([
        _event('one', EncodedEvent(kind: 'event', bytes: Uint8List(0))),
        _event('one', EncodedEvent.streamDeleted()),
      ]),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('one'),
        ),
      ),
    );
  });

  test('accepts deletion and erased events on the same stream', () {
    expect(
      _commandWithEvents([
        _event('one', EncodedEvent.eventErased()),
        _event('one', EncodedEvent.streamDeleted()),
      ]).events,
      hasLength(2),
    );
  });

  test('accepts repeated deletion markers', () {
    expect(
      _commandWithEvents([
        _event('one', EncodedEvent.streamDeleted()),
        _event('one', EncodedEvent.streamDeleted()),
      ]).events,
      hasLength(2),
    );
  });

  test('accepts application events on another stream', () {
    expect(
      _commandWithEvents([
        _event('one', EncodedEvent.streamDeleted()),
        _event('two', EncodedEvent(kind: 'event', bytes: Uint8List(0))),
      ]).events,
      hasLength(2),
    );
  });

  test('copies events into an unmodifiable list', () {
    final events = [_event('one', EncodedEvent.eventErased())];
    final stored = _commandWithEvents(events);

    events.add(_event('one', EncodedEvent.streamDeleted()));

    expect(stored.events, hasLength(1));
    expect(
      () => stored.events.add(_event('one', EncodedEvent.eventErased())),
      throwsUnsupportedError,
    );
  });
}

StoredCommand _commandWithEvents(List<StoredCommandEvent> events) =>
    StoredCommand(
      blobs: const [],
      commandId: const CommandId('actor', 1),
      dependency: CommandDependency(),
      occuredAt: DateTime.utc(2026),
      events: events,
    );

StoredCommandEvent _event(String streamPath, EncodedEvent encodedEvent) =>
    StoredCommandEvent(
      streamPath: streamPath,
      encodedEvent: encodedEvent,
      occuredAt: DateTime.utc(2026),
    );
