import '../dvv.dart';
import '../event.dart';

class ReadResult<T> {
  final List<T> data;
  final int cursor; // aka position

  new(this.data, this.cursor);
}

class ChangeNotification {
  final bool isLocal;
  final int position;

  new({required this.isLocal, required this.position});
}

/// Persists ESS events in position order.
abstract interface class EventLog {
  /// Appends at the next position, starting at zero.
  /// Each sequence must be positive and unique for its actor.
  Future<void> save(StoredEvent event);

  /// Reads events in ascending position order, strictly after [cursor].
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize);

  /// Returns up to [pageSize] events ahead of [fromDvv] for their actor,
  /// in ascending position order.
  Future<List<ReplicatedEvent>> getReplicationEvents(Dvv fromDvv, int pageSize);
}
