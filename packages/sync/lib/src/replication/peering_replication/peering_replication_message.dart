import 'package:peering/peering.dart';

/// A complete peering snapshot.
final class PeeringReplicationMessage {
  final PeeringState state;

  new(this.state);
}
