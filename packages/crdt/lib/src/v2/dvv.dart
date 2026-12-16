// import 'dart:typed_data';
//
// import 'package:claudare_crypto/crypto.dart';
// import 'package:common/common.dart';
//
// /// Dotted Version Vector
// class Dvv implements Comparable<Dvv> {
//   final Map<PublicKey, int> value;
//
//   const new(this.value);
//
//   new zero() : this({});
//
//   /// Decodes a vector from the UTF-8 JSON produced by [toBytes].
//   factory Dvv.fromBytes(Uint8List bytes) {
//     final sequences = JsonConverter.decode<Map<String, dynamic>>(bytes);
//     return Dvv({
//       for (final entry in sequences.entries)
//         PublicKey.fromString(entry.key): entry.value as int,
//     });
//   }
//
//   /// Encodes actor keys and their sequences as a UTF-8 JSON object.
//   Uint8List toBytes() => JsonConverter.encode({
//     for (final entry in value.entries) entry.key.toString(): entry.value,
//   });
//
//   /// Compares sequences in actor-key order, treating absent actors as zero.
//   /// Use [doesDominate] to check causal dominance.
//   @override
//   int compareTo(Dvv other) {
//     final actors = {...value.keys, ...other.value.keys}.toList()..sort();
//     for (final actor in actors) {
//       final order = getSequence(actor).compareTo(other.getSequence(actor));
//       if (order != 0) return order;
//     }
//     return 0;
//   }
//
//   @override
//   bool operator ==(Object other) =>
//       identical(this, other) || other is Dvv && compareTo(other) == 0;
//
//   @override
//   int get hashCode => Object.hashAllUnordered(
//     value.entries
//         .where((e) => e.value != 0)
//         .map((e) => Object.hash(e.key, e.value)),
//   );
//
//   bool doesDominate(Dvv other) {
//     return other.value.entries.every(
//       (entry) => getSequence(entry.key) >= entry.value,
//     );
//   }
//
//   int getSequence(PublicKey actor) {
//     if (value[actor] == null) {
//       return 0;
//     }
//     return value[actor]!;
//   }
//
//   void setSequence(PublicKey actor, int newValue) {
//     value[actor] = newValue;
//   }
//
//   bool canApply(EventId id, Dvv other) {
//     final sequence = getSequence(id.actor);
//     if (id.sequence != sequence + 1) {
//       // out of order
//       return false;
//     }
//     // also we need to have all of the dependencies
//     return doesDominate(other);
//   }
//
//   Dvv clone() {
//     return Dvv(Map.of(value));
//   }
//
//   Dvv cloneNext(PublicKey actor) {
//     final next = clone();
//     if (next.value[actor] == null) {
//       next.value[actor] = 1;
//     } else {
//       next.value[actor] = next.value[actor]! + 1;
//     }
//     return next;
//   }
// }
