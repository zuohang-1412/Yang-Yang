import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人本机偏好', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    Future<String> login(String suffix) async {
      final sms = await repo.sendCode('1000000$prefix$suffix');
      return (await repo.verify(
        sms,
        sms.developmentCode,
        '禾',
      )).profile.yangyangId;
    }

    await login('73');
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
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

    await tap('我的助手');
    await tap('我的偏好');
    await wait('保存 7 天');
    await t.enterText(find.byType(TextField).last, '周日下午');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await tap('保存 7 天');
    await wait('来源：本人输入');
    await tap('确认保存在本机');
    await wait('已记住：周日下午');
    await t.pageBack();
    await t.pumpAndSettle();
    await tap('我的助手');
    await tap('我的偏好');
    await wait('已记住：周日下午');
    await wait('来源：本人输入');
    await wait('到期：');
    await t.enterText(find.byType(TextField).last, '周日上午');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await tap('更正偏好');
    await tap('取消');
    await wait('已记住：周日下午');
    await t.enterText(find.byType(TextField).last, '周日上午');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await tap('更正偏好');
    await tap('确认更正');
    await wait('已记住：周日上午');
    await t.pageBack();
    await t.pumpAndSettle();
    await tap('我的助手');
    await tap('我的偏好');
    await tap('生成新建议');
    await wait('建议安排：周日上午');
    expect(find.textContaining('周日下午'), findsNothing);
    await repo.signOut();
    await wait('账号已切换');
    expect(find.textContaining('周日上午'), findsNothing);
    expect(find.textContaining('周日下午'), findsNothing);
  });
}
