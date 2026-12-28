import 'package:id_generator/src/id_generator.dart';
import 'package:id_generator/src/uuid4.dart';

class IdGeneratorRandom implements IdGenerator {
  @override
  String generateId() => Uuid4.random().toString();
}
