import 'dart:io';

import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';
import 'package:ess/ess.dart' show MemoryEventLog;
import 'package:notes/application/note_system.dart';
import 'package:path/path.dart' as path;
import 'package:peering/peering.dart';
import 'package:support_directory/support_directory.dart';

class FakeSupportDirectory implements SupportDirectory {
  @override
  Future<Directory> getDirectory() async => Directory('unused');

  @override
  Future<String> getFilePath(String filename) async =>
      path.join((await getDirectory()).path, filename);

  @override
  Future<void> delete() async {}
}

class TestPeering extends Peering {
  final PublicKey key;
  TestPeering({PublicKey? key}) : this._(key ?? PublicKey.staticValue(900));
  TestPeering._(this.key) : super(eventLog: MemoryEventLog(), actor: key);

  Future<TestPeering> ready({bool registered = true}) async {
    await init();
    if (registered) await selfRegister('Test device');
    return this;
  }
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
    await members.updateProxyTransport(
      ProxyTransportConfig(url: 'ws://localhost:7000', group: '0'),
    );
  }
  return NoteSystem(
    identity: StaticKeyPair(publicKey: members.key),
    peering: members,
    eventStore: eventStore ?? MemoryEventStore(),
  );
}
