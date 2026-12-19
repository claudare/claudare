import 'package:cqrs/cqrs.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:test/test.dart';

void main() {
  test('mergeVector retains the highest sequence for each actor', () {
    final history = CommandDependency({'a': 2, 'b': 4});
    final merged = history
        .mergeVector(const CommandId('a', 5))
        .mergeVector(const CommandId('b', 1))
        .mergeVector(const CommandId('c', 3));

    expect(merged.values, {'a': 5, 'b': 4, 'c': 3});
    expect(history.values, {'a': 2, 'b': 4});
  });

  test('event IDs round trip through binary encoding', () {
    final id = EventId('actor', 2, 3);
    final writer = BinaryWriter();
    id.encode(writer);

    expect(EventId.decode(BinaryReader(writer.takeBytes())), id);
  });

  test('event IDs expose their command ID', () {
    final id = EventId('actor', 2, 3);
    expect(id.commandId, const CommandId('actor', 2));
  });

  test('event IDs reject negative indexes', () {
    expect(() => EventId('actor', 1, -1), throwsFormatException);
  });

  test('dependencies compare causal histories', () {
    final dependency = CommandDependency({'alice': 3, 'bob': 4});
    final frontier = CommandDependency({'alice': 3, 'bob': 5});
    expect(frontier.contains(dependency), isTrue);
    expect(dependency.contains(frontier), isFalse);
    expect(frontier.contains(CommandDependency({'unknown': 1})), isFalse);
    expect(frontier.value('unknown'), 0);
  });

  test('advance accepts only the next command for an actor', () {
    final dependency = CommandDependency({'alice': 3});
    expect(
      dependency.advance(const CommandId('alice', 4)),
      CommandDependency({'alice': 4}),
    );
    expect(dependency.value('alice'), 3);
    for (final sequence in [2, 3, 5]) {
      expect(
        () => dependency.advance(CommandId('alice', sequence)),
        throwsStateError,
      );
    }
  });

  test('dependency equality and hashing ignore insertion order', () {
    final first = CommandDependency({'alice': 2, 'bob': 1});
    final second = CommandDependency({'bob': 1, 'alice': 2});
    expect(first, second);
    expect(first.hashCode, second.hashCode);
    expect({first, second}, hasLength(1));
    expect(first, isNot(CommandDependency({'alice': 1, 'bob': 2})));
  });

  test('dependency constructor copies and freezes its input', () {
    final values = {'alice': 1};
    final dependency = CommandDependency(values);
    values['alice'] = 2;
    expect(dependency.value('alice'), 1);
    expect(() => dependency.values['alice'] = 3, throwsUnsupportedError);
  });

  test('zero sequences mean no dependency', () {
    expect(CommandDependency({'unknown': 0}), CommandDependency());
  });

  test('negative dependency sequences are rejected', () {
    expect(() => CommandDependency({'alice': -1}), throwsFormatException);
  });

  test('builder retains the greatest sequence for each actor', () {
    final builder = CommandDependencyBuilder()
      ..apply(const CommandId('alice', 2))
      ..apply(const CommandId('bob', 3))
      ..apply(const CommandId('alice', 1))
      ..apply(const CommandId('alice', 2))
      ..apply(const CommandId('alice', 4));
    expect(builder.finish(), CommandDependency({'alice': 4, 'bob': 3}));
  });

  test('builder returns independent immutable snapshots', () {
    final builder = CommandDependencyBuilder()
      ..apply(const CommandId('alice', 1));
    final snapshot = builder.finish();
    builder.apply(const CommandId('alice', 2));
    expect(snapshot, CommandDependency({'alice': 1}));
    expect(builder.finish(), CommandDependency({'alice': 2}));
  });
}
