// import 'package:claudare_crypto/crypto.dart';
// import 'package:ess/ess.dart';
// import 'package:test/test.dart';
//
// void main() {
//   final a = PublicKey.staticValue(1);
//   final b = PublicKey.staticValue(2);
//
//   test('equivalent sequences compare equal regardless of insertion order', () {
//     final first = Dvv({a: 3, b: 12});
//     final second = Dvv({b: 12, PublicKey.staticValue(3): 0, a: 3});
//     expect(first, second);
//     expect(first.compareTo(second), 0);
//     expect(first.hashCode, second.hashCode);
//   });
//
//   test('orders concurrent vectors by the first differing actor', () {
//     final first = Dvv({a: 1, b: 3});
//     final second = Dvv({b: 2, a: 2});
//     expect(first, isNot(second));
//     expect(first.compareTo(second), isNegative);
//     expect(second.compareTo(first), isPositive);
//   });
//
//   for (final MapEntry(key: name, value: vector) in {
//     'an empty vector': Dvv.zero(),
//     'a vector with multiple actors': Dvv({a: 3, b: 12}),
//   }.entries) {
//     test('round trips $name', () {
//       final restored = Dvv.fromBytes(vector.toBytes());
//       expect(restored, vector);
//     });
//   }
// }
