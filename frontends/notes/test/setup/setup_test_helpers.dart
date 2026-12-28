import 'dart:io';

import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:id_generator/uuid.dart';
import 'package:notes/application/note_system.dart';
import 'package:path/path.dart' as path;
import 'package:peering/peering.dart';
import 'package:support_directory/support_directory.dart';
import 'package:transport_proxy/transport_proxy.dart';

class FakeSupportDirectory implements SupportDirectory {
  @override
  Future<Directory> getDirectory() async => Directory('unused');

  @override
  Future<String> getFilePath(String filename) async =>
      path.join((await getDirectory()).path, filename);

  @override
  Future<void> delete() async {}
}

class TestPeering implements Peering {
  final PublicKey key;
  TestPeering({PublicKey? key}) : key = key ?? PublicKey.staticValue(900);
  late final Peering _peering;

  Future<TestPeering> ready({bool registered = true}) async {
    _peering = await Peering.create(MemoryPeeringStore(), key);
    if (registered) await changeName('Test device');
    return this;
  }

  @override
  PublicKey get ownPublicKey => key;
  @override
  PeerData get ownData => _peering.ownData;
  @override
  PublicKey? getPublicKeyFromDiscoveryId(Uuid4 id) =>
      _peering.getPublicKeyFromDiscoveryId(id);
  @override
  String get name => _peering.name;
  @override
  bool get isRemoved => _peering.isRemoved;
  @override
  Stream<PublicKey> get changes => _peering.changes;
  @override
  List<PeerData> get activePeers => _peering.activePeers;
  @override
  ProxyTransportConfig? get proxyConfig => _peering.proxyConfig;
  @override
  PeerStatus getPeerStatus(PublicKey publicKey) =>
      _peering.getPeerStatus(publicKey);
  @override
  Future<void> changeName(String name) => _peering.changeName(name);
  @override
  Future<void> removePeer(PublicKey publicKey) =>
      _peering.removePeer(publicKey);
  @override
  Future<void> updateProxyConfig(ProxyTransportConfig? config) =>
      _peering.updateProxyConfig(config);
  @override
  PeeringState getReplicationData() => _peering.getReplicationData();
  @override
  Future<void> mergeReplicationData(PeeringState data, {PublicKey? source}) =>
      _peering.mergeReplicationData(data, source: source);
}

Future<NoteSystem> testSystem({
  bool actor = true,
  bool syncEnabled = true,
  TestPeering? peering,
  EventStore? eventStore,
}) async {
  final members = peering ?? TestPeering();
  await members.ready(registered: actor);
  if (actor && syncEnabled) {
    await members.updateProxyConfig(
      ProxyTransportConfig(url: 'ws://localhost:7000', group: '0'),
    );
  }
  return NoteSystem(
    identity: StaticKeyPair(publicKey: members.key),
    peering: members,
    eventStore: eventStore ?? MemoryEventStore(),
  );
}
