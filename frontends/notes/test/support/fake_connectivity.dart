import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sync/sync.dart';

class FakeConnectivity extends Fake implements Connectivity {
  final _updates = StreamController<ConnectivitySnapshot>.broadcast();

  @override
  ConnectivitySnapshot snapshot = ConnectivitySnapshot(
    connection: ConnectionState.idle,
  );

  @override
  Stream<ConnectivitySnapshot> get changes => _updates.stream;

  void publish(ConnectivitySnapshot value) {
    snapshot = value;
    _updates.add(value);
  }

  @override
  Future<void> close() => _updates.close();
}
