import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/account_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人改名与换绑', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    final sms1 = await repo.sendCode('1000000${prefix}81');
    final initial = await repo.verify(sms1, sms1.developmentCode, '禾');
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
      await t.tap(await wait(label));
      await t.pumpAndSettle();
    }

    await wait('欢迎回来');
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    await tap('本人资料与换绑');
    await t.enterText(find.byType(TextField).first, '新禾');
    await tap('保存昵称');
    await wait('昵称已更新');
    await t.enterText(find.byType(TextField).at(1), '1000000${prefix}83');
    await tap('获取换绑验证码');
    final risk = t.widget<Text>(await wait('模拟换绑码')).data!;
    await t.enterText(find.byType(TextField).at(2), risk.split(' ').last);
    await tap('确认换绑');
    await wait('号码已被重新分配');
    await t.enterText(find.byType(TextField).at(1), '1000000${prefix}82');
    await tap('获取换绑验证码');
    final sms = t.widget<Text>(await wait('模拟换绑码')).data!;
    await t.enterText(find.byType(TextField).at(2), sms.split(' ').last);
    await tap('确认换绑');
    await wait('已换绑');
    final after = await repo.restore();
    expect(after!.yangyangId, initial.profile.yangyangId);
    expect(after.nickname, '新禾');
  });
}
