import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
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
  testWidgets('首页保存期限与退出', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900009817' : '13900009818',
      '禾',
    );
    final owner = (await repo.diaryOwner())!;
    await diaryRows(
      owner,
      append: {'author': owner, 'body': '虚构本机日记', 'backup': false},
    );
    await diaryRows(
      owner,
      append: {'author': owner, 'body': '不列备份', 'backup': true},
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

    Future<void> tap(Finder f) async {
      for (var i = 0; i < 100 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('保存期限'));
    await tap(find.text('7 天'));
    expect(find.textContaining('虚构本机日记'), findsWidgets);
    expect(find.textContaining('不列备份'), findsNothing);
    await tap(find.text('取消'));
    expect(find.text('当前：持续保留'), findsOneWidget);
    await tap(find.text('7 天'));
    await tap(find.text('确认调整'));
    expect(find.text('当前：7 天'), findsOneWidget);
    await tap(find.text('持续保留'));
    await tap(find.text('确认调整'));
    await tap(find.text('30 天'));
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.textContaining('虚构本机日记'), findsNothing);
  });
}
