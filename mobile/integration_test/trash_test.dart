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
  testWidgets('首页私人日记恢复与退出', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    await testAccount(
      repo,
      Platform.isIOS ? '13900009720' : '13900009721',
      '禾',
    );
    final owner = (await repo.diaryOwner())!;
    final row = (await diaryRows(
      owner,
      append: {
        'author': owner,
        'body': '虚构七日恢复',
        'backup': false,
        'subject': '自己',
        'time': DateTime.now().toIso8601String(),
        'date': false,
      },
    )).first;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      for (var i = 0; i < 100 && !t.any(f); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.ensureVisible(f.first);
      await t.pumpAndSettle();
      await t.tap(f.first);
      await t.pumpAndSettle();
    }

    await tap(find.text('私人日记'));
    await tap(find.text('时光'));
    await tap(find.text('删除记录'));
    await tap(find.text('取消'));
    expect((await diaryRows(owner)).first['id'], row['id']);
    await tap(find.text('删除记录'));
    await tap(find.text('30 天'));
    await tap(find.text('7 天').hitTestable());
    await tap(find.text('确认删除'));
    await tap(find.text('本机回收站'));
    final bin = (await diaryRows(owner, includeTrash: true)).first;
    expect(
      DateTime.parse(bin['expiresAt'])
          .difference(DateTime.parse(bin['trashedAt'])),
      const Duration(days: 7),
    );
    await tap(find.text('恢复'));
    await tapWait(t);
    expect((await diaryRows(owner)).first['id'], row['id']);
    await tap(find.text('删除记录'));
    await tap(find.text('确认删除'));
    await tap(find.text('本机回收站'));
    await tap(find.text('永久删除'));
    await tap(find.text('取消'));
    expect((await diaryRows(owner, includeTrash: true)).first['id'], row['id']);
    await tap(find.text('永久删除'));
    await tap(find.text('确认永久清除'));
    for (var i = 0; i < 100 && !t.any(find.text('已永久清除')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('已永久清除'), findsOneWidget);
    expect(
      (await diaryRows(
        owner,
        includeTrash: true,
      )).any((e) => e['id'] == row['id']),
      false,
    );
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('虚构七日恢复'), findsNothing);
  });
}

Future<void> tapWait(WidgetTester t) async {
  for (int i = 0; i < 100 && !t.any(find.text('已恢复为私人日记')); i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(find.text('已恢复为私人日记'), findsOneWidget);
}
