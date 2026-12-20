import 'package:integration_test/integration_test.dart';

import '../test/action_check_test.dart' as checks;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  checks.scenarios();
}
