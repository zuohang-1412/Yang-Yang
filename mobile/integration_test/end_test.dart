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
                  homeName: "我们的小家",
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

    await tap('伴侣关系');
    await tap('停止我的共享');
    await tap('确认停止');
    await wait('已停止我的共享，伴侣关系保留');
    await open(const String.fromEnvironment('B'));
    await tap('伴侣关系');
    await wait('对方的共享已停止');
    await tap('解除伴侣关系');
    await tap('解除伴侣关系');
    await tap('确认解除');
    await wait('已解除伴侣关系，双方仍在家中');
    await open(const String.fromEnvironment('A'));
    await tap('伴侣关系');
    await wait('已解除伴侣关系，双方仍在家中');
  });
}
