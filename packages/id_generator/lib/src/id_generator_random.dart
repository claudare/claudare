import 'package:id_generator/src/id_generator.dart';
import 'package:id_generator/src/uuid_v4.dart';

class IdGeneratorRandom implements IdGenerator {
  @override
  String generateId() => UuidV4.secureRandom().toString();
}
