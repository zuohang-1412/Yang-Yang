import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:uuid/uuid.dart';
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
  testWidgets('同一对话入口，建家和换账号后不带入旧内容', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    // 使用独立的两位 PREFIX，先为尾号 64 的虚构账号准备 --solo 建档同意。
    const prefix = String.fromEnvironment('PREFIX');
    await testAccount(repo, '1390000${prefix}64', '禾');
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

    await tap('我的助手');
    expect(find.byTooltip('助手设置'), findsNothing);
    expect(find.text('个人空间'), findsNothing);
    await t.enterText(find.byType(TextField), '明天 11:00 去公园');
    await t.tap(find.byTooltip('发送'));
    await t.pumpAndSettle();
    await wait('去公园');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await repo.authenticated((api, token) async {
      final consent = await api.checkSoloChild(token);
      await api.registerSoloChild(
        SoloChildRequest(
          consentId: consent.consentId,
          requestId: const Uuid().v4(),
          nickname: '苗苗',
          parentRole: 'mother',
        ),
        token,
      );
    });
    Future<FamilyOverview> home() => repo.authenticated(
      (api, token) async => (await api.myFamilies(token)).items.single,
    );
    final before = await home();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: AssistantButton())),
      ),
    );
    await t.pumpAndSettle();
    await tap('我的助手');
    expect(find.textContaining('去公园'), findsNothing);
    expect(find.textContaining(before.name), findsNothing);
    expect(find.textContaining('我和家人的信息'), findsNothing);
    await t.enterText(find.byType(TextField), '明天 11:00 约禾吃饭');
    await t.tap(find.byTooltip('发送'));
    await t.pumpAndSettle();
    await wait('约禾吃饭');
    expect((await home()).toJson(), before.toJson());
    await repo.signOut();
    await testAccount(repo, '1390000${prefix}65', '远');
    await t.pumpAndSettle();
    await wait('账号已切换');
    expect(find.textContaining('禾'), findsNothing);
  });
}
