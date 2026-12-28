@Deprecated('Use Uuid4.random() or Uuid4Factory instead.')
abstract interface class IdGenerator {
  String generateId();
}
