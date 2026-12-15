import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:common/common.dart';

/// A relay endpoint used to complete pairing.
class Relay {
  final String url;
  final String group;

  new({required this.url, required this.group});
}

/// The pairing payload shown or scanned through a QR code.
class PairingMessage {
  final PublicKey initiator;
  final String token;
  final Relay relay;

  new({required this.initiator, required this.token, required this.relay});

  Map<String, dynamic> toJson() => {
    'initiator': initiator.toString(),
    'token': token,
    'relay': {'url': relay.url, 'group': relay.group},
  };

  factory PairingMessage.fromJson(Map<String, dynamic> json) {
    final relay = json['relay'] as Map<String, dynamic>;
    return PairingMessage(
      initiator: PublicKey.fromString(json['initiator'] as String),
      token: json['token'] as String,
      relay: Relay(
        url: relay['url'] as String,
        group: relay['group'] as String,
      ),
    );
  }

  /// Encodes this message as UTF-8 JSON bytes.
  Uint8List toBytes() => JsonConverter.encode(toJson());

  factory PairingMessage.fromBytes(Uint8List bytes) => PairingMessage.fromJson(
    JsonConverter.decode<Map<String, dynamic>>(bytes),
  );
}
