import 'dart:typed_data';

import 'dvv.dart';
import 'event_id.dart';

abstract interface class EventCodec<T> {
  T decode(Uint8List bytes);
  Uint8List encode(T event);
}

class StoredEvent {
  final int position;
  final EventId id;
  final Dvv dep;
  final Uint8List bytes;

  new({
    required this.position,
    required this.id,
    required this.dep,
    required this.bytes,
  });
}

class ReplicatedEvent {
  final EventId id;
  final Dvv dep;
  final Uint8List bytes;

  new({required this.id, required this.dep, required this.bytes});
}

class EventEnvelope<T> {
  final EventId id;
  final Dvv dep;
  final T event;

  new({required this.id, required this.dep, required this.event});
}
