import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/independent_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人另行申请，监护人确认后本人核对结果', (t) async {
    Future<void> open(String token) async {
      await t.pumpWidget(const SizedBox.shrink());
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        const ProviderScope(child: MaterialApp(home: IndependentScreen())),
      );
      await t.pumpAndSettle();
    }

    Future<void> wait(String label) async {
      for (
        var i = 0;
        i < 60 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining(label), findsOneWidget);
    }

    Future<void> tap(String label) async {
      await wait(label);
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    const kid = String.fromEnvironment('KID');
    await open(kid);
    await tap('申请独立管理');
    await wait('等待全部');
    await open(const String.fromEnvironment('ADULT'));
    await tap('同意交接');
    await wait('交接完成');
    await open(kid);
    await wait('已由本人独立管理');
  });
}
