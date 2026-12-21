import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/family/presentation/partnership.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('单方停共享与解除', (t) async {
    Future<void> open(String token) async {
      await t.pumpWidget(const SizedBox.shrink());
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: token,
      });
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: PartnershipPanel(
                  const String.fromEnvironment('HOME'),
                  '小禾',
                  () async {},
                ),
              ),
            ),
          ),
        ),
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
      expect(find.textContaining(label), findsWidgets);
    }

    Future<void> tap(String label) async {
      await wait(label);
      await t.ensureVisible(find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await open(const String.fromEnvironment('A'));

    await tap('查看伴侣共享与解除影响');
    await tap('停止我的共享');
    await wait('我方已停止');
    await open(const String.fromEnvironment('B'));
    await tap('查看伴侣共享与解除影响');
    await wait('对方已停止');
    await tap('解除情侣关系');
    await tap('确认解除');
    await wait('双方伴侣共享已停止');
    await open(const String.fromEnvironment('A'));
    await tap('查看伴侣共享与解除影响');
    await wait('双方伴侣共享已停止');
  });
}
