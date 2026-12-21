import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/account_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('申请注销', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    final sms1 = await repo.sendCode('1000000${prefix}79');
    await repo.verify(sms1, sms1.developmentCode, '禾');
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
    Future<void> preview() async {
      await tap('申请注销');
      await t.enterText(find.byType(TextField).last, '1000000${prefix}79');
      await tap('获取注销验证码');
      final sms = t.widget<Text>(await wait('模拟注销码')).data!;
      await t.enterText(find.byType(TextField).last, sms.split(' ').last);
      await tap('核验并查看影响');
      await wait('共享空间');
      await tap('导出本人资料到剪贴板');
      await wait('已复制');
    }

    await preview();
    await tap('取消申请');
    expect((await repo.restore())!.nickname, '禾');
    await preview();
    await tap('继续确认');
    await tap('确认提交注销申请');
    await wait('已提交');
    expect(await repo.restore(), isNull);
  });
}
