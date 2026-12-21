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
  testWidgets('首页只汇总本人今天的记录和私人待办，退出清空', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);

    final suffix = DateTime.now().microsecondsSinceEpoch.toString();
    await testAccount(repo, '139${suffix.substring(suffix.length - 8)}', '禾');
    final owner = (await repo.diaryOwner())!;
    Future<bool> verify() async => await repo.diaryOwner() == owner;
    final now = DateTime.now();
    await diaryRows(
      owner,
      append: {
        'author': owner,
        'subject': '自己',
        'date': false,
        'time': now.toIso8601String(),
        'text': '虚构正文',
      },
    );
    for (final title in ['虚构缓存', '虚构散步']) {
      final rows = await todoRows(owner, append: title, verify: verify);
      await todoDue(owner, rows.first.id, now.millisecondsSinceEpoch, verify);
      if (title == '虚构缓存') {
        await todoState(owner, rows.first.id, 'sent', verify);
      }
    }
    expect((await homeSummary(owner, now)).todayTodos, 1);
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();

    final counts = find.text('今天记录 1 条 · 待办 1 项');
    for (int i = 0; i < 100 && !t.any(counts); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(counts, findsOneWidget);
    expect(find.text('虚构散步'), findsOneWidget);
    expect(find.text('虚构缓存'), findsNothing);
    expect(find.text('虚构正文'), findsNothing);
    await t.ensureVisible(find.text('虚构散步'));
    await t.tap(find.text('虚构散步'));
    await t.pumpAndSettle();
    expect(counts, findsNothing);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('虚构散步'), findsNothing);
  });
}
