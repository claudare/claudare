import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:cqrs/cqrs.dart';

part 'actor_created.dart';
part 'actor_joined.dart';
part 'actor_removed.dart';

sealed class ActorEvent {
  const new();
}
