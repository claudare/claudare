import 'package:claudare_crypto/crypto.dart';

import 'event_id.dart';

/// Dotted Version Vector
class Dvv {
  final Map<PublicKey, int> value;

  const new(this.value);

  new zero() : this({});

  bool doesDominate(Dvv other) {
    return other.value.entries.every(
      (entry) => getSequence(entry.key) >= entry.value,
    );
  }

  int getSequence(PublicKey actor) {
    if (value[actor] == null) {
      return 0;
    }
    return value[actor]!;
  }

  void setSequence(PublicKey actor, int newValue) {
    value[actor] = newValue;
  }

  bool canApply(EventId id, Dvv other) {
    final sequence = getSequence(id.actor);
    if (id.sequence != sequence + 1) {
      // out of order
      return false;
    }
    // also we need to have all of the dependencies
    return doesDominate(other);
  }

  Dvv clone() {
    return Dvv(Map.of(value));
  }

  Dvv cloneNext(PublicKey actor) {
    final next = clone();
    if (next.value[actor] == null) {
      next.value[actor] = 1;
    } else {
      next.value[actor] = next.value[actor]! + 1;
    }
    return next;
  }
}
