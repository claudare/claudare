import 'dart:async';

import 'event.dart';

/// TODO: rename to something better like EssResolver.
abstract interface class State<TEvent> {
  /// Applies one event, leaving the state unchanged on rejection.
  FutureOr<void> apply(EventEnvelope<TEvent> envelope);
}

/// Provides empty states for replaying the committed event log.
abstract interface class StateFactory<TEvent, TState extends State<TEvent>> {
  /// Returns a fresh or reset state with zero events applied.
  FutureOr<TState> create();
}
