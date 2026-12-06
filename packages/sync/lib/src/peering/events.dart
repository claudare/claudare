import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';

class PeeringEventCodec implements EventCodec<PeeringEvent> {
  @override
  PeeringEvent decode(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json case {'actor': final String key}) {
      if (key.length > 44) {
        throw const FormatException('Invalid peer key');
      }
      final PublicKey actor;
      try {
        actor = PublicKey.fromString(key);
      } on ArgumentError {
        throw const FormatException('Invalid peer key');
      }
      return switch (json) {
        {'type': 'add', 'name': final String name} => PeerAdded(
          actor: actor,
          name: name,
        ),
        {'type': 'rename', 'newName': final String name} => PeerRenamed(
          actor: actor,
          newName: name,
        ),
        {'type': 'remove'} => PeerRemoved(actor: actor),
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
          PeerAdded(:final name) => {'type': 'add', 'name': name},
          PeerRenamed(:final newName) => {'type': 'rename', 'newName': newName},
          PeerRemoved() => {'type': 'remove'},
        },
      }),
    );
  }
}

sealed class PeeringEvent {
  final PublicKey actor;

  new({required this.actor});
}

class PeerAdded extends PeeringEvent {
  final String name;

  new({required super.actor, required this.name});
}

class PeerRemoved extends PeeringEvent {
  new({required super.actor});
}

class PeerRenamed extends PeeringEvent {
  final String newName;

  new({required super.actor, required this.newName});
}
