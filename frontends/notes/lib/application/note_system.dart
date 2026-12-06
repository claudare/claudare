import 'package:cqrs/cqrs.dart';
import 'package:claudare_crypto/crypto.dart';
import 'package:peering/peering.dart';

/// Notes, settings, and actor identities stored in one database.
class NoteSystem {
  final StaticKeyPair identity;
  final Peering peering;
  final EventStore eventStore;

  const NoteSystem({
    required this.identity,
    required this.peering,
    required this.eventStore,
  });
}
