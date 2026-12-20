import 'package:yangyang/features/family/presentation/invitations_screen.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/presentation/account_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('双入口与切换账号', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    // 使用独立的两位 PREFIX，先为尾号 64 的虚构账号准备 --solo 建档同意。
    const prefix = String.fromEnvironment('PREFIX');
    final sms1 = await repo.sendCode('1000000${prefix}64');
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

    await tap('我的助手');
    await wait('登录人：禾');
    await wait('用途：核对本人');
    await tap('查询当前对象');
    await tap('选为待办对象');
    await wait('待办对象：禾');
    await t.pageBack();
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
        child: const MaterialApp(home: InvitationsScreen()),
      ),
    );
    await t.pumpAndSettle();
    await tap('我的助手');
    await wait('当前空间：${before.name}');
    await wait('登录人：禾');
    await tap('查询当前对象');
    await tap('选为待办对象');
    await wait('待办对象：${before.name}');
    expect((await home()).toJson(), before.toJson());
    await tap('个人空间');
    expect(find.textContaining('查询结果：'), findsNothing);
    expect(find.textContaining('待办对象：'), findsNothing);
    await tap('查询当前对象');
    await tap('选为待办对象');
    await repo.signOut();
    final next = await repo.sendCode('1000000${prefix}65');
    await repo.verify(next, next.developmentCode, '远');
    await t.pumpAndSettle();
    await wait('账号已切换');
    expect(find.textContaining('禾'), findsNothing);
  });
}
