import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant_controls.dart';
import 'package:yangyang/features/action_check.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人操作入口', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const prefix = String.fromEnvironment('PREFIX');
    Future<String> login(String suffix) async {
      return (await testAccount(
        repo,
        '1390000$prefix$suffix',
        '禾',
      )).profile.yangyangId;
    }

    final owner = await login('69');
    final slot = 'yangyang.development.preference.$owner.personal';
    const store = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: AssistantControls(
            true,
            IdentityRepository.sessionRevision.value,
          ),
        ),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = label == '查询当前对象'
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

    await tap('操作演示');
    await tap('按操作确认（模拟）');
    await tap('发消息');
    final fields = find.descendant(
      of: find.byType(ActionCheck),
      matching: find.byType(TextField),
    );
    await t.enterText(fields.first, 'YY01');
    await t.enterText(fields.last, '明天散步');
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await tap('预览本次操作');
    await wait('正文：明天散步');
    await tap('本人确认发消息');
    await wait('已确认一次');
    await tap('预览本次操作');
    await wait('本人确认发消息');
    await tap('排队待确认');
    await wait('已排队');
    await tap('暂停授权');
    await wait('已暂停');
    expect(find.textContaining('已排队'), findsNothing);
    await tap('重核并重新授权');
    await wait('暂停授权');
    expect(find.text('本人确认发消息'), findsNothing);
    await tap('预览本次操作');
    await wait('本人确认发消息');
    await tap('撤回授权');
    await wait('已撤回');
    await tap('授权历史');
    await wait('已暂停，原预览');
    expect(find.text('本人确认发消息'), findsNothing);
    expect(await store.read(key: slot), isNull);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.byType(ActionCheck), findsNothing);
    expect(find.textContaining('明天散步'), findsNothing);
  });
}
