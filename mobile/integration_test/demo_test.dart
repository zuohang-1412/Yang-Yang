import 'package:integration_test/integration_test.dart';

import '../test/demo_test.dart' as demo;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  demo.main();
}
