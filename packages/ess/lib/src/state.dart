import 'event.dart';

/// TODO: rename to something better like EssResolver.
abstract interface class State<TEvent> {
  /// Event is applied on success. Changes rolled back on failure
  void apply(EventEnvelope<TEvent> envelope);
}

/// This is used to create the state.
/// In the future, this could give the serialized state actually :)
abstract interface class StateFactory<TEvent, TState extends State<TEvent>> {
  TState create();
}
