import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:common/common.dart';

/// A relay endpoint used to complete pairing.
class PairingRelayConfig {
  final String url;
  final String group;

  new({required this.url, required this.group});
}

/// The pairing payload shown or scanned through a QR code.
class PairingMessage {
  final PublicKey initiator;
  final String name;
  final PairingRelayConfig? relay;

  new({required this.initiator, required this.name, this.relay});

  Map<String, dynamic> toJson() => {
    'initiator': initiator.toString(),
    'name': name,
    if (relay case final relay?)
      'relay': {'url': relay.url, 'group': relay.group},
  };

  factory PairingMessage.fromJson(Map<String, dynamic> json) {
    if (json case {
      'initiator': final String initiator,
      'name': final String name,
    }) {
      final relay = switch (json['relay']) {
        null => null,
        {'url': final String url, 'group': final String group} =>
          PairingRelayConfig(url: url, group: group),
        _ => throw const FormatException('Invalid pairing relay'),
      };
      return PairingMessage(
        initiator: PublicKey.fromString(initiator),
        name: name,
        relay: relay,
      );
    }
    throw const FormatException('Invalid pairing message');
  }

  /// Encodes this message as UTF-8 JSON bytes.
  Uint8List toBytes() => JsonConverter.encode(toJson());

  factory PairingMessage.fromBytes(Uint8List bytes) {
    final json = JsonConverter.decode<Object?>(bytes);
    if (json is Map<String, dynamic>) return PairingMessage.fromJson(json);
    throw const FormatException('Invalid pairing message');
  }
}
