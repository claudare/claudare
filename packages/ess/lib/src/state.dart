import 'event.dart';

abstract interface class State<T> {
  /// Event is applied on success. Changes rolled back on failure
  void apply(RuntimeEvent<T> event);
}

/// This is used to create the state.
/// In the future, this could give the serialized state actually :)
abstract interface class StateFactory<T> {
  State<T> create();
}
