import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

/// Binary records sent by the proxy client.
sealed class ProxyClientMessage {
  static final codec = BinaryCodec<ProxyClientMessage>(
    encode: (message, w) {
      switch (message) {
        case ProxyClientMessageKeepalive():
          w.writeUint8(ProxyClientMessageKeepalive._type);
        case ProxyClientMessageDiscovery(:final discoveryId):
          w.writeUint8(ProxyClientMessageDiscovery._type);
          discoveryId.encode(w);
        case ProxyClientMessageWithdraw():
          w.writeUint8(ProxyClientMessageWithdraw._type);
        case ProxyClientMessageDirect(:final socketId, :final data):
          w.writeUint8(ProxyClientMessageDirect._type);
          w.writeVarUint(socketId);
          w.writeBytes(data);
      }
    },
    decode: (r) {
      try {
        return switch (r.readUint8()) {
          ProxyClientMessageKeepalive._type => ProxyClientMessageKeepalive(),
          ProxyClientMessageDiscovery._type => ProxyClientMessageDiscovery(
            discoveryId: Uuid4.decode(r),
          ),
          ProxyClientMessageWithdraw._type => ProxyClientMessageWithdraw(),
          ProxyClientMessageDirect._type => ProxyClientMessageDirect(
            socketId: r.readVarUint(),
            data: r.readBytes(r.availableBytes),
          ),
          _ => throw const FormatException('Unknown proxy message'),
        };
      } on RangeError {
        throw const FormatException('Invalid proxy message');
      }
    },
  );

  const new();
}

/// Sent after ten seconds without outgoing traffic.
class ProxyClientMessageKeepalive extends ProxyClientMessage {
  static const _type = 0;

  const new();
}

/// This device publishes its discovery initially and if it changes.
class ProxyClientMessageDiscovery extends ProxyClientMessage {
  static const _type = 1;

  final Uuid4 discoveryId;

  const new({required this.discoveryId});
}

/// Advertising stopped while the socket remains connected.
class ProxyClientMessageWithdraw extends ProxyClientMessage {
  static const _type = 2;

  const new();
}

/// Routes opaque [data] to the destination [socketId] in the sender's room.
class ProxyClientMessageDirect extends ProxyClientMessage {
  static const _type = 3;

  final int socketId;
  final Uint8List data;

  const new({required this.socketId, required this.data});
}
