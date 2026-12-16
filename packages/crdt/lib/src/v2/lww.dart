// import 'dvv.dart';
//
// class EventId {
//   final PublicKey actor;
//   final int sequence;
//
//   new(this.actor, this.sequence);
// }
//
// /// Keeps the string written by the greatest full event version.
// class _LwwString {
//   Dvv _version = Dvv.zero();
//   String? _value;
//
//   _LwwString(this._value);
//
//   String? get value => _value;
//
//   void assign(String? candidate, Dvv dep, EventId id) {
//     final version = dep.clone()..setSequence(id.actor, id.sequence);
//     if (version.compareTo(_version) > 0) {
//       _value = candidate;
//       _version = version;
//     }
//   }
// }
