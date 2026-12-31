import 'dart:typed_data';

import 'package:id_generator/uuid.dart';
import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  final id = Uuid4.staticValue(1);
  final data = Uint8List.fromList([0, 255, 1]);
  final client = ProxyClientMessage.codec;
  final server = ProxyServerMessage.codec;
  for (final message in <ProxyClientMessage>[
    const ProxyClientMessageKeepalive(),
    const ProxyClientMessageLink(socketId: 300, linkId: 512),
    const ProxyClientMessageLinkAck(socketId: 300, linkId: 512),
    const ProxyClientMessageLinkClose(socketId: 300, linkId: 512),
    const ProxyClientMessageWithdraw(),
    ProxyClientMessageDiscovery(discoveryId: id),
    ProxyClientMessageSendData(socketId: 256, data: data),
  ]) {
    test('${message.runtimeType} survives a binary round trip', () {
      final bytes = client.toBinary(message);
      final decoded = client.fromBinary(bytes);
      expect(decoded.runtimeType, message.runtimeType);
      expect(client.toBinary(decoded), bytes);
    });
  }
  for (final message in <ProxyServerMessage>[
    const ProxyServerMessageKeepalive(),
    const ProxyServerMessageLink(socketId: 300, linkId: 512),
    const ProxyServerMessageLinkAck(socketId: 300, linkId: 512),
    const ProxyServerMessageLinkClose(socketId: 300, linkId: 512),
    const ProxyServerMessageWithdraw(socketId: 255),
    const ProxyServerMessageLeft(socketId: 2),
    ProxyServerMessageDiscovery(socketId: 3, discoveryId: id),
    ProxyServerMessageReceiveData(socketId: 256, data: data),
  ]) {
    test('${message.runtimeType} survives a binary round trip', () {
      final bytes = server.toBinary(message);
      final decoded = server.fromBinary(bytes);
      expect(decoded.runtimeType, message.runtimeType);
      expect(server.toBinary(decoded), bytes);
    });
  }
  for (final frame in [
    [255],
    [1, 1],
    [0, 0],
    [2, 128],
  ]) {
    test('invalid frame $frame is rejected', () {
      final bytes = Uint8List.fromList(frame);
      expect(() => client.fromBinary(bytes), throwsFormatException);
      expect(() => server.fromBinary(bytes), throwsFormatException);
    });
  }
}
