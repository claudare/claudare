import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';

class PeeringEventCodec implements EventCodec<PeeringEvent> {
  @override
  PeeringEvent decode(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json case {'actor': final String key}) {
      final PublicKey actor;
      try {
        actor = PublicKey.fromString(key);
      } on ArgumentError {
        throw const FormatException('Invalid peer key');
      }
      return switch (json) {
        {'type': PeerSelfRegistered.type, 'name': final String name} =>
          PeerSelfRegistered(actor: actor, name: name),
        {'type': PeerRenamed.type, 'newName': final String name} => PeerRenamed(
          actor: actor,
          newName: name,
        ),
        {'type': PeerRemoved.type} => PeerRemoved(actor: actor),
        {'type': PeerAccepted.type} => PeerAccepted(actor: actor),
        _ => throw const FormatException('Invalid peering event'),
      };
    }
    throw const FormatException('Missing peer key');
  }

  @override
  Uint8List encode(PeeringEvent event) {
    return utf8.encode(
      jsonEncode({
        'actor': event.actor.toString(),
        ...switch (event) {
          PeerSelfRegistered(:final name) => {
            'type': PeerSelfRegistered.type,
            'name': name,
          },
          PeerRenamed(:final newName) => {
            'type': PeerRenamed.type,
            'newName': newName,
          },
          PeerRemoved() => {'type': PeerRemoved.type},
          PeerAccepted() => {'type': PeerAccepted.type},
        },
      }),
    );
  }
}

sealed class PeeringEvent {
  final PublicKey actor;

  new({required this.actor});
}

/// Records a peer's self-registration and initial name.
class PeerSelfRegistered extends PeeringEvent {
  static const type = 'self.registered';

  final String name;

  new({required super.actor, required this.name});
}

class PeerRemoved extends PeeringEvent {
  static const type = 'removed';

  new({required super.actor});
}

class PeerRenamed extends PeeringEvent {
  static const type = 'renamed';

  final String newName;

  new({required super.actor, required this.newName});
}

/// Grants trust to a peer, including on replicas that have never seen it.
class PeerAccepted extends PeeringEvent {
  static const type = 'accepted';

  new({required super.actor});
}
