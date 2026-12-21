import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('首页提醒、权限回退与退出', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    await testAccount(
      repo,
      Platform.isIOS ? '13900009715' : '13900009716',
      '禾',
    );
    final owner = (await repo.diaryOwner())!;
    await vault.delete(key: 'reminders.v1.$owner');
    const notify = bool.fromEnvironment('TEST_SYSTEM_NOTIFICATION');
    if (notify) {
      await vault.write(
        key: 'reminders.v1.$owner',
        value: jsonEncode({
          'rules': [
            [false, 0, 0],
            [false, 0, 0],
            [false, 0, 0],
          ],
          'seen': [],
        }),
      );
    }
    Future<bool> verify() async => await repo.diaryOwner() == owner;
    final rows = await todoRows(owner, append: '虚构私人事项', verify: verify);
    await todoDue(
      owner,
      rows.first.id,
      DateTime.now().millisecondsSinceEpoch - 1000,
      verify,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    final bell = find.byTooltip('提醒与免打扰');
    for (int i = 0; i < 50 && !t.any(bell); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(seconds: 1));
    await t.tap(bell);
    await t.pumpAndSettle();
    for (int i = 0; i < 50 && !t.any(find.textContaining('应用内 · ')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('虚构私人事项'), findsNothing);
    expect(find.textContaining('应用内 · '), findsWidgets);
    final due = find.widgetWithText(SwitchListTile, '到期');
    expect(
      find.descendant(
        of: due,
        matching: find.textContaining(RegExp(r'应用内 · [1-9]')),
      ),
      findsOneWidget,
    );
    await t.tap(find.text('到期'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('返回首页'));
    await t.pumpAndSettle();
    await t.tap(bell);
    await t.pumpAndSettle();
    expect(
      t.widget<SwitchListTile>(find.byType(SwitchListTile).at(1)).value,
      isTrue,
    );
    if (notify) {
      for (int i = 0; i < 60; i++) {
        await t.pump(const Duration(milliseconds: 100));
        final data = jsonDecode(
          (await vault.read(key: 'reminders.v1.$owner'))!,
        );
        if ((data['seen'] as List).isNotEmpty) break;
      }
      await t.pump(const Duration(seconds: 3));
      final data = jsonDecode((await vault.read(key: 'reminders.v1.$owner'))!);
      expect(data['seen'], isNotEmpty);
    }
    await t.ensureVisible(find.text('本人规则与到期事项'));
    await t.tap(find.text('本人规则与到期事项'));
    await t.pumpAndSettle();
    expect(find.text('虚构私人事项'), findsWidgets);
    await t.tap(find.text('按本人规则提示'));
    await t.pumpAndSettle();
    expect(find.text('检查时间 09:30'), findsOneWidget);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('虚构私人事项'), findsNothing);
  });
}
