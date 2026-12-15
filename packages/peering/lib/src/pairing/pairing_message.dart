import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:common/common.dart';
import 'package:peering/src/peering/transport.dart';

/// The pairing payload shown or scanned through a QR code.
class PairingMessage {
  final PublicKey initiator;
  final String name;
  final ProxyTransportConfig? relay;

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
          ProxyTransportConfig(url: url, group: group),
        _ => throw const FormatException('Invalid pairing relay'),
      };
      try {
        return PairingMessage(
          initiator: PublicKey.fromString(initiator),
          name: name,
          relay: relay,
        );
      } on ArgumentError {
        throw const FormatException('Invalid pairing public key');
      }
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
