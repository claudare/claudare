import 'dart:typed_data';

import 'package:cqrs/src/cqrs/command/command_context.dart' show CommandStream;

abstract interface class CommandContextBlobApi {
  Future<String> save(Uint8List data);
  Future<Uint8List?> read(String blobId);
  void delete(String blobId);
}

/// Provides streams, IDs, and logging to command handlers.
abstract interface class CommandContextApi {
  CommandContextBlobApi get blob;

  /// Generates a unique id. Defaults to uuid in prod.
  String generateId();

  /// Replay streams to ensure data consistency and to establish dependencies.
  CommandStream<TEvent> stream<TEvent extends Object>(String streamPath);
}
