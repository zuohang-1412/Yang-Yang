import 'package:material_ui/material_ui.dart';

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
  testWidgets('首页缓存与助手隔离', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900009921' : '13900009922',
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

    for (final scenario in {
      '模拟经过 30 天': '版本到期',
      '模拟撤权': '已撤权',
      '模拟永久清除': '已永久清除',
    }.entries) {
      await tap(find.text('试用模拟云版本'));
      expect(find.text('可恢复 2 个版本'), findsOneWidget);
      await tap(find.text('恢复春游 · 29 天前'));
      expect(find.text('临时副本：约好踏青'), findsOneWidget);
      await tap(find.text(scenario.key));
      expect(find.text('可恢复 0 个版本'), findsOneWidget);
      expect(find.text('${scenario.value}，旧请求已拦截'), findsOneWidget);
      await tap(find.text('关闭模拟'));
    }
    await tap(find.text('检查预览缓存'));
    await tap(find.text('清理预览缓存'));
    await t.ensureVisible(find.textContaining('已清理'));
    expect(find.textContaining('原件保留'), findsOneWidget);
    Navigator.of(t.element(find.text('检查预览缓存'))).pop();
    await t.pumpAndSettle();
    await tap(find.byTooltip("返回首页"));
    await tap(find.text('我的助手'));
    await tap(find.text('我的偏好'));
    await tapField(t);
    await tap(find.text('保存 7 天'));
    await tap(find.text('确认保存在本机'));
    await tap(find.text('清空记忆'));
    await tap(find.text('确认清空'));
    for (int i = 0; i < 80 && !t.any(find.textContaining('已清空')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('已清空'), findsOneWidget);
    expect(
      (await diaryRows(owner)).any((row) => row['body'] == '虚构本机日记'),
      isTrue,
    );
    await repo.signOut();
    await t.pumpAndSettle();
  });
}

Future<void> tapField(WidgetTester t) async {
  for (int i = 0; i < 80 && !t.any(find.text('保存 7 天')); i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  await t.enterText(find.byType(TextField).last, '虚构晨跑');
  await t.testTextInput.receiveAction(TextInputAction.done);
  await t.pumpAndSettle();
}
