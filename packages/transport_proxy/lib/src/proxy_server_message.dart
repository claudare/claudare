import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

/// Binary records sent by the proxy server.
sealed class ProxyServerMessage {
  static final codec = BinaryCodec<ProxyServerMessage>(
    encode: (message, w) {
      switch (message) {
        case ProxyServerMessageKeepalive():
          w.writeUint8(ProxyServerMessageKeepalive._type);
        case ProxyServerMessageDiscovery(:final socketId, :final discoveryId):
          w.writeUint8(ProxyServerMessageDiscovery._type);
          w.writeVarUint(socketId);
          discoveryId.encode(w);
        case ProxyServerMessageWithdraw(:final socketId):
          w.writeUint8(ProxyServerMessageWithdraw._type);
          w.writeVarUint(socketId);
        case ProxyServerMessageLeft(:final socketId):
          w.writeUint8(ProxyServerMessageLeft._type);
          w.writeVarUint(socketId);
        case ProxyServerMessageReceiveData(:final socketId, :final data):
          w.writeUint8(ProxyServerMessageReceiveData._type);
          w.writeVarUint(socketId);
          w.writeVarBytes(data);
        case ProxyServerMessageLink(:final socketId, :final linkId):
          w.writeUint8(ProxyServerMessageLink._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
        case ProxyServerMessageLinkAck(:final socketId, :final linkId):
          w.writeUint8(ProxyServerMessageLinkAck._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
        case ProxyServerMessageLinkClose(:final socketId, :final linkId):
          w.writeUint8(ProxyServerMessageLinkClose._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
      }
    },
    decode: (r) {
      try {
        return switch (r.readUint8()) {
          ProxyServerMessageKeepalive._type => ProxyServerMessageKeepalive(),
          ProxyServerMessageDiscovery._type => ProxyServerMessageDiscovery(
            socketId: r.readVarUint(),
            discoveryId: Uuid4.decode(r),
          ),
          ProxyServerMessageWithdraw._type => ProxyServerMessageWithdraw(
            socketId: r.readVarUint(),
          ),
          ProxyServerMessageLeft._type => ProxyServerMessageLeft(
            socketId: r.readVarUint(),
          ),
          ProxyServerMessageReceiveData._type => ProxyServerMessageReceiveData(
            socketId: r.readVarUint(),
            data: r.readVarBytes(),
          ),
          ProxyServerMessageLink._type => ProxyServerMessageLink(
            socketId: r.readVarUint(),
            linkId: r.readVarUint(),
          ),
          ProxyServerMessageLinkAck._type => ProxyServerMessageLinkAck(
            socketId: r.readVarUint(),
            linkId: r.readVarUint(),
          ),
          ProxyServerMessageLinkClose._type => ProxyServerMessageLinkClose(
            socketId: r.readVarUint(),
            linkId: r.readVarUint(),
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

class ProxyServerMessageKeepalive extends ProxyServerMessage {
  static const _type = 0;

  const new();
}

/// A current or updated advertisement for [socketId].
class ProxyServerMessageDiscovery extends ProxyServerMessage {
  static const _type = 1;

  final int socketId;
  final Uuid4 discoveryId;

  const new({required this.socketId, required this.discoveryId});
}

/// Advertising stopped while the socket remains connected.
class ProxyServerMessageWithdraw extends ProxyServerMessage {
  static const _type = 2;
  final int socketId;
  const new({required this.socketId});
}

/// The peer has left the room.
class ProxyServerMessageLeft extends ProxyServerMessage {
  static const _type = 3;

  final int socketId;

  const new({required this.socketId});
}

/// A record from the server-assigned source [socketId].
class ProxyServerMessageReceiveData extends ProxyServerMessage {
  static const _type = 4;

  final int socketId;
  final Uint8List data;

  const new({required this.socketId, required this.data});
}

/// Requests a virtual link using the next ID for this socket pair.
class ProxyServerMessageLink extends ProxyServerMessage {
  static const _type = 5;
  final int socketId;
  final int linkId;

  const new({required this.socketId, required this.linkId});
}

/// Confirms the requested virtual link.
class ProxyServerMessageLinkAck extends ProxyServerMessage {
  static const _type = 6;
  final int socketId;
  final int linkId;

  const new({required this.socketId, required this.linkId});
}

/// Declines or terminates a virtual link.
class ProxyServerMessageLinkClose extends ProxyServerMessage {
  static const _type = 7;
  final int socketId;
  final int linkId;

  const new({required this.socketId, required this.linkId});
}
