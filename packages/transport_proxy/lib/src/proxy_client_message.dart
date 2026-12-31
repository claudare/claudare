import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:pro_binary/pro_binary.dart';
import 'package:pro_binary_ext/pro_binary_ext.dart';

import 'proxy_server_message.dart';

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
        case ProxyClientMessageSendData(:final socketId, :final data):
          w.writeUint8(ProxyClientMessageSendData._type);
          w.writeVarUint(socketId);
          w.writeBytes(data);
        case ProxyClientMessageLink(:final socketId, :final linkId):
          w.writeUint8(ProxyClientMessageLink._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
        case ProxyClientMessageLinkAck(:final socketId, :final linkId):
          w.writeUint8(ProxyClientMessageLinkAck._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
        case ProxyClientMessageLinkClose(:final socketId, :final linkId):
          w.writeUint8(ProxyClientMessageLinkClose._type);
          w.writeVarUint(socketId);
          w.writeVarUint(linkId);
        case ProxyClientMessageWithdraw():
          w.writeUint8(ProxyClientMessageWithdraw._type);
      }
    },
    decode: (r) {
      try {
        return switch (r.readUint8()) {
          ProxyClientMessageKeepalive._type => ProxyClientMessageKeepalive(),
          ProxyClientMessageDiscovery._type => ProxyClientMessageDiscovery(
            discoveryId: Uuid4.decode(r),
          ),
          ProxyClientMessageSendData._type => ProxyClientMessageSendData(
            socketId: r.readVarUint(),
            data: r.readBytes(r.availableBytes),
          ),
          ProxyClientMessageWithdraw._type => ProxyClientMessageWithdraw(),
          ProxyClientMessageLink._type => ProxyClientMessageLink(
            socketId: r.readVarUint(),
            linkId: r.readVarUint(),
          ),
          ProxyClientMessageLinkAck._type => ProxyClientMessageLinkAck(
            socketId: r.readVarUint(),
            linkId: r.readVarUint(),
          ),
          ProxyClientMessageLinkClose._type => ProxyClientMessageLinkClose(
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

/// A record routed to one socket in the sender's room.
sealed class ProxyClientDirectMessage extends ProxyClientMessage {
  final int socketId;
  const new({required this.socketId});

  ProxyServerMessage forward(int senderId);
}

/// Sends a record to the destination [socketId].
class ProxyClientMessageSendData extends ProxyClientDirectMessage {
  static const _type = 2;

  final Uint8List data;

  const new({required super.socketId, required this.data});

  @override
  ProxyServerMessage forward(int senderId) =>
      ProxyServerMessageReceiveData(socketId: senderId, data: data);
}

/// Advertising stopped while the socket remains connected.
class ProxyClientMessageWithdraw extends ProxyClientMessage {
  static const _type = 3;

  const new();
}

/// Requests a virtual link using the next ID for this socket pair.
class ProxyClientMessageLink extends ProxyClientDirectMessage {
  static const _type = 4;
  final int linkId;

  const new({required super.socketId, required this.linkId});

  @override
  ProxyServerMessage forward(int senderId) =>
      ProxyServerMessageLink(socketId: senderId, linkId: linkId);
}

/// Confirms the requested virtual link.
class ProxyClientMessageLinkAck extends ProxyClientDirectMessage {
  static const _type = 5;
  final int linkId;

  const new({required super.socketId, required this.linkId});

  @override
  ProxyServerMessage forward(int senderId) =>
      ProxyServerMessageLinkAck(socketId: senderId, linkId: linkId);
}

/// Declines or terminates a virtual link.
class ProxyClientMessageLinkClose extends ProxyClientDirectMessage {
  static const _type = 6;
  final int linkId;

  const new({required super.socketId, required this.linkId});

  @override
  ProxyServerMessage forward(int senderId) =>
      ProxyServerMessageLinkClose(socketId: senderId, linkId: linkId);
}
