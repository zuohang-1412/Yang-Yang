import 'dart:convert';

import 'package:yangyang/features/reminders.dart';
import 'package:yangyang/features/birthday_rule.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  testWidgets('生日规则取消、创建、自动触发、期限与换号', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    final phone =
        '139${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}';
    await testAccount(repo, phone, '虚构禾');
    final owner = (await repo.diaryOwner())!;
    Future<bool> verify() async => await repo.diaryOwner() == owner;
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
    await t.tap(find.byTooltip('生日规则'));
    await t.pumpAndSettle();
    final now = DateTime.now();
    String offset(int n) => dayCode(DateTime(now.year, now.month, now.day + n));
    Future<void> fill(int i, String value) async {
      final f = find.byType(TextField).at(i);
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await fill(0, '生日提前 30 天提醒我');
    await fill(2, offset(31).substring(4));
    await fill(4, offset(3));
    await tap('预览规则');
    await tap('取消');
    expect(await todoRows(owner), isEmpty);
    expect(await checkBirthday(owner, verify), '尚无持续授权');
    await tap('预览规则');
    await tap('确认创建');
    expect(await todoRows(owner), hasLength(1));
    expect(await checkBirthday(owner, verify), '尚无持续授权');
    await fill(0, '');
    await fill(1, '20');
    await fill(2, offset(22).substring(4));
    await tap('持续授权自动创建');
    await tap('预览规则');
    await tap('确认持续授权');
    expect(await todoRows(owner), hasLength(1));
    final trigger = DateTime(now.year, now.month, now.day + 2);
    for (var i = 0; i < 2; i++) {
      await checkBirthday(owner, verify, clock: trigger);
    }
    expect(await todoRows(owner), hasLength(2));
    expect(
      await checkBirthday(
        owner,
        verify,
        clock: DateTime(trigger.year + 1, trigger.month, trigger.day),
      ),
      contains('期限'),
    );
    Navigator.pop(t.element(find.byType(Scaffold).last));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('条件草稿'));
    await t.pumpAndSettle();
    await tap('管理自动化');
    for (var i = 0; i < 60 && !t.any(find.text('暂停')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await tap('暂停');
    expect(await checkBirthday(owner, verify, clock: trigger), contains('暂停'));
    final paused = await automationStatus(owner, verify);
    expect(paused.history.first, contains('跳过 · 暂停'));
    expect(await stoppedTasks(owner), hasLength(1));
    await tap('恢复');
    expect(await stoppedTasks(owner), hasLength(1));
    await tap('删除');
    await tap('取消');
    expect((await automationStatus(owner, verify)).info, isNotNull);
    await tap('删除');
    await tap('确认删除');
    expect(await stoppedTasks(owner), hasLength(1));
    var checks = 0;
    await expectLater(
      checkBirthday(
        owner,
        () async => ++checks < 3,
        confirm: (md: offset(1).substring(4), days: 1, hour: 0, end: offset(2)),
        automatic: true,
      ),
      throwsStateError,
    );

    expect(await checkBirthday(owner, verify), '尚无持续授权');
    expect(await todoRows(owner), hasLength(2));
    final rule = (md: offset(1).substring(4), days: 1, hour: 0, end: offset(2));
    await checkBirthday(owner, verify, confirm: rule, automatic: true);
    await automationStatus(owner, verify, action: '失权');
    expect(await stoppedTasks(owner), hasLength(2));
    expect(await checkBirthday(owner, verify), contains('暂停'));
    await automationStatus(owner, verify, action: '恢复');
    expect(await stoppedTasks(owner), hasLength(2));
    await automationStatus(owner, verify, action: '删除');
    expect(await todoRows(owner), hasLength(3));
    Navigator.pop(t.element(find.byType(Scaffold).last));
    await t.pumpAndSettle();
    Navigator.pop(t.element(find.byType(Scaffold).last));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('生日规则'));
    await t.pumpAndSettle();
    await fill(1, '20');
    await fill(2, offset(22).substring(4));
    await fill(4, offset(3));
    await tap('预览规则');
    expect(find.text('核对生日规则'), findsOneWidget);
    await repo.signOut();
    await t.pumpAndSettle();
    expect(find.text('核对生日规则'), findsNothing);
    await testAccount(repo, '138${phone.substring(3)}', '虚构苗');
    final other = (await repo.diaryOwner())!;
    expect(other, isNot(owner));
    expect(
      await checkBirthday(
        other,
        () async => await repo.diaryOwner() == other,
        clock: trigger,
      ),
      '尚无持续授权',
    );
    expect(await todoRows(other), isEmpty);
    await expectLater(checkBirthday(owner, verify), throwsStateError);
    await repo.signOut();
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await testAccount(repo, phone, '虚构禾');
    expect(await verify(), isTrue);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    await checkBirthday(
      owner,
      verify,
      clock: yesterday,
      confirm: (md: offset(0).substring(4), days: 1, hour: 0, end: offset(-1)),
      automatic: true,
    );
    expect(await stoppedTasks(owner), hasLength(3));
    expect(await todoRows(owner), hasLength(4));
    await checkBirthday(
      owner,
      verify,
      confirm: (md: offset(3).substring(4), days: 3, hour: 0, end: offset(2)),
      automatic: true,
    );
    expect(await stoppedTasks(owner), hasLength(3));
    final key = 'reminders.v1.$owner';
    final old = jsonDecode((await vault.read(key: key))!);
    expect(old['grant'], isNotNull);
    old['conditions'] = [0, 1, 2];
    await vault.write(key: key, value: jsonEncode(old));
    await t.pumpWidget(
      MaterialApp(home: Scaffold(body: ReminderBell(owner, repo))),
    );
    for (var i = 0; i < 80; i++) {
      await t.pump(const Duration(milliseconds: 100));
      if (jsonDecode((await vault.read(key: key))!)['grant'] != old['grant']) {
        break;
      }
    }
    final fresh = jsonDecode((await vault.read(key: key))!);
    expect(fresh['grant'], isNot(old['grant']));
    expect(fresh['conditions'], isEmpty);
    expect(
      (fresh['history'] as List).where((e) => e.contains('会话授权已失效')),
      hasLength(3),
    );
    final status = await automationStatus(owner, verify);
    expect(status.paused, isTrue);
    expect(status.history.join(), contains('失权'));
    expect(await stoppedTasks(owner), hasLength(4));
    expect(await todoRows(owner), hasLength(5));
    await repo.signOut();
  });
}
