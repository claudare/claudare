import '../dvv.dart';
import '../event.dart';

class ReadResult<T> {
  final List<T> data;
  final int cursor; // aka position

  new(this.data, this.cursor);
}

/// Persists ESS events in position order for a single writer.
abstract interface class EventLog {
  /// Appends [event] and returns its storage-assigned position.
  Future<int> save(ReplicatedEvent event);

  /// Reads events in ascending position order, strictly after [cursor].
  Future<ReadResult<StoredEvent>> readPage(int cursor, int pageSize);

  /// Returns up to [pageSize] events ahead of [fromDvv] for their actor,
  /// in ascending position order.
  Future<List<ReplicatedEvent>> getReplicationEvents(Dvv fromDvv, int pageSize);

  /// Clears the [EventLog].
  Future<void> reset();
}
