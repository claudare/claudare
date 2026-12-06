import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:ess/ess.dart';
import 'package:peering/src/peering/transport.dart';

class PeeringEventCodec implements EventCodec<PeeringEvent> {
  @override
  PeeringEvent decode(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json case {'type': ProxyUpdated.type}) {
      if (json case {'url': null, 'group': null}) {
        return ProxyUpdated(config: null);
      }
      if (json case {'url': final String url, 'group': final String group}) {
        return ProxyUpdated(
          config: ProxyTransportConfig(url: url, group: group),
        );
      }
      throw const FormatException('Invalid proxy configuration');
    }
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
        if (event case PeerMembershipEvent(:final actor))
          'actor': actor.toString(),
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
          ProxyUpdated(:final config) => {
            'type': ProxyUpdated.type,
            'url': config?.url,
            'group': config?.group,
          },
        },
      }),
    );
  }
}

sealed class PeeringEvent {}

/// A [PeeringEvent] concerning a specific peer.
sealed class PeerMembershipEvent extends PeeringEvent {
  final PublicKey actor;

  new({required this.actor});
}

/// Records a peer's self-registration and initial name.
class PeerSelfRegistered extends PeerMembershipEvent {
  static const type = 'self.registered';

  final String name;

  new({required super.actor, required this.name});
}

class PeerRemoved extends PeerMembershipEvent {
  static const type = 'removed';

  new({required super.actor});
}

class PeerRenamed extends PeerMembershipEvent {
  static const type = 'renamed';

  final String newName;

  new({required super.actor, required this.newName});
}

/// Grants trust to a peer, including on replicas that have never seen it.
class PeerAccepted extends PeerMembershipEvent {
  static const type = 'accepted';

  new({required super.actor});
}

/// Replaces the proxy configuration for the peering group.
class ProxyUpdated extends PeeringEvent {
  static const type = 'proxy.updated';

  final ProxyTransportConfig? config;

  new({required this.config});
}
