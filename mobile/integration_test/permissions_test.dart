import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('仅查看授权', (t) async {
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
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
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

    await tap('我的助手');
    await tap('查询当前对象');
    await wait('查询结果：');
    await tap('起草本次摘要');
    await wait('摘要草稿：');
    await tap('助手权限中心');
    await wait('允许本次查看 · 起草摘要');
    await wait('无记忆授权');
    await wait('无执行授权');
    expect(await store.read(key: slot), isNull);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.textContaining('摘要草稿'), findsNothing);
  });
}
