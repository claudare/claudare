import 'package:flutter/widgets.dart';
import 'package:sync/sync.dart';

/// Provides the current sync runtime.
class NoteSyncProvider extends InheritedWidget {
  final SyncCoordinator? coordinator;

  const NoteSyncProvider({super.key, required super.child, this.coordinator});

  static NoteSyncProvider? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoteSyncProvider>();

  static NoteSyncProvider of(BuildContext context) =>
      maybeOf(context) ?? (throw StateError('No NoteSyncProvider found'));

  @override
  bool updateShouldNotify(NoteSyncProvider oldWidget) =>
      coordinator != oldWidget.coordinator;
}
