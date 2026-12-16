import '../peering/peering.dart';
import 'peering_store.dart';

/// Keeps the latest snapshot in memory.
class MemoryPeeringStore implements PeeringStore {
  PeeringState? _state;

  @override
  Future<void> set(PeeringState value) async {
    _state = value;
  }

  @override
  Future<PeeringState?> get() async => _state;

  @override
  Future<void> clear() async {
    _state = null;
  }
}
