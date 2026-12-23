import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/assistant_controls.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('仅查看授权', (t) async {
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
        child: MaterialApp(
          home: AssistantControls(
            false,
            IdentityRepository.sessionRevision.value,
          ),
        ),
      ),
    );
    Future<Finder> wait(String label) async {
      final f = label == '查看我的秧秧 ID'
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

    await tap('查看我的秧秧 ID');
    await wait('查询结果：');
    await tap('生成简短摘要');
    await wait('摘要草稿：');
    await t.tap(find.byTooltip('助手设置'));
    await t.pumpAndSettle();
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
