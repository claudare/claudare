import 'package:flutter/widgets.dart';
import 'package:sync/sync.dart';

/// Provides connectivity for the Notes status screens.
class NoteSyncProvider extends InheritedWidget {
  final Connectivity? connectivity;

  const NoteSyncProvider({super.key, required super.child, this.connectivity});

  static NoteSyncProvider? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoteSyncProvider>();

  static NoteSyncProvider of(BuildContext context) =>
      maybeOf(context) ?? (throw StateError('No NoteSyncProvider found'));

  @override
  bool updateShouldNotify(NoteSyncProvider oldWidget) =>
      connectivity != oldWidget.connectivity;
}
