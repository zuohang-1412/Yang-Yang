import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/account_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人改名与换绑', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    final initial = await testAccount(repo, '1390000${prefix}81', '禾');
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: AccountScreen()),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = find.textContaining(label);
      for (int i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsOneWidget);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      return f;
    }

    Future<void> tap(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      final button = find.text(label);
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    await wait('，禾');
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    await tap('编辑资料');
    await t.enterText(find.byType(TextField).first, '新禾');
    await tap('保存');
    await wait('新禾');
    await tap('账号与安全');
    await tap('换绑手机号');
    Future<void> change(String password, String phone) async {
      await t.enterText(find.byType(TextField).first, password);
      await tap('下一步');
      await t.enterText(find.byType(TextField).first, phone);
      await tap('下一步');
      await tap('确认换绑');
    }

    await change('invalid-password', '1390000${prefix}83');
    await wait('当前密码有误');
    await change(testPassword, '1390000${prefix}82');
    await wait('已换绑');
    final after = await repo.restore();
    expect(after!.yangyangId, initial.profile.yangyangId);
    expect(after.nickname, '新禾');
  });
}
