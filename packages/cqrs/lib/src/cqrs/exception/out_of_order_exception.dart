import 'package:cqrs/src/cqrs/command/command_id.dart';

/// A command whose sequence or dependencies prevent it from being appended.
class OutOfOrderException implements Exception {
  final CommandId commandId;

  const OutOfOrderException(this.commandId);

  @override
  String toString() =>
      'OutOfOrderException: Command $commandId is out of order';
}
