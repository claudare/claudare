import '../peering/peering.dart';

/// Stores a single immutable [PeeringState].
abstract interface class PeeringStore {
  Future<void> set(PeeringState value);
  Future<PeeringState?> get();
  Future<void> clear();
}
