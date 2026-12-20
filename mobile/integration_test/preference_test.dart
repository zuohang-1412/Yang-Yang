import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS deliver its initial accessibility state before the test records
  // the baseline number of semantics handles on a standalone cold launch.
  if (Platform.isIOS && const bool.fromEnvironment('PROBE')) {
    setUpAll(() => Future<void>.delayed(const Duration(seconds: 3)));
  }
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

    final owner = await login('73');
    final slot = 'yangyang.development.preference.$owner.personal';
    const store = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final probe = 'test.restart.$owner';
    final previousPid = await store.read(key: probe);
    if (previousPid != null) {
      expect(previousPid, isNot(pid.toString()));
      expect(await store.read(key: slot), isNotNull);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = label == '仅本次使用'
          ? find.text(label)
          : find.textContaining(label);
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
    if (previousPid != null) {
      expect(await store.read(key: slot), isNull);
      await store.delete(key: probe);
      debugPrint('Verified restart $previousPid -> $pid');
      expect(find.textContaining('周日上午'), findsNothing);
      expect(find.text('生成新建议'), findsNothing);
      return;
    }
    for (final action in ['忽略', '拒绝', '长期保存']) {
      await t.enterText(find.byType(TextField).last, '我喜欢晨跑');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await tap('仅本次使用');
      await wait('建议记住');
      expect(await store.read(key: slot), isNull);
      await tap(action);
      if (action == '长期保存') {
        await wait('来源：本人本次输入');
        await wait('365 天');
        expect(await store.read(key: slot), isNull);
        await tap('确认保存在本机');
        await wait('已记住：我喜欢晨跑');
        await tap('生成新建议');
        await wait('建议安排：我喜欢晨跑');
        await tap('忘记偏好');
        await tap('确认忘记');
        await wait('保存 7 天');
      }
      expect(await store.read(key: slot), isNull);
      await t.pageBack();
      await t.pumpAndSettle();
      await tap('我的助手');
      await tap('我的偏好');
      await wait('保存 7 天');
      expect(find.textContaining('晨跑'), findsNothing);
      expect(find.text('生成新建议'), findsNothing);
    }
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
    await tap('停止建议');
    await wait('已记住：周日上午');
    expect(find.textContaining('建议安排'), findsNothing);
    await tap('生成新建议');
    final old = await store.read(key: slot);
    expect(old, isNotNull);
    await tap('忘记偏好');
    await tap('确认忘记');
    await wait('保存 7 天');
    expect(find.textContaining('周日上午'), findsNothing);
    expect(await store.read(key: slot), isNull);
    await repo.signOut();
    await wait('账号已切换');
    expect(find.textContaining('周日上午'), findsNothing);
    expect(find.textContaining('周日下午'), findsNothing);
    if (const bool.fromEnvironment('PROBE')) {
      await store.write(key: slot, value: old);
      await store.write(key: probe, value: pid.toString());
      debugPrint('Restart probe ready $pid');
    }
  });
}
