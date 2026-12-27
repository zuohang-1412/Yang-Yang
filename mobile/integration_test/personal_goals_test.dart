import 'dart:async';

import 'package:yangyang/features/goal.dart';
import 'package:yangyang/features/goals.dart';
import 'package:yangyang/features/reminders.dart' show todoReminders;
import 'package:yangyang/features/course_schedule.dart' show coursePending;
import 'package:yangyang/features/diary_store.dart' show diaryRows;
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人目标独立回看', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9996));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder f) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await settle();
      expect(
        f,
        findsOneWidget,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
      await t.ensureVisible(f);
      await settle();
      await t.tap(f.hitTestable());
      await settle();
    }

    Future<void> login(int n) async {
      await t.enterText(find.byType(TextField).first, '1390000$n');
      await t.enterText(find.byType(TextField).at(1), 'fictional-test-$n');
      await tap(find.text('登录'));
      expect(find.byTooltip('个人空间'), findsOneWidget);
    }

    Future<void> logout() async {
      await tap(find.text('我的').last);
      await tap(find.text('退出此设备'));
      await tap(find.text('确认退出'));
      expect(find.text('手机号登录'), findsOneWidget);
    }

    Future<void> trust(int n) async {
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, token) async {
        final devices = await api.deviceBoard(token);
        if (!devices.here.trusted) {
          expect(devices.canRecover, isTrue);
          final approved = await api.approveDevice(
            DeviceApproval(
              password: 'fictional-test-$n',
              recover: true,
              code: devices.here.code,
            ),
            token,
          );
          expect(approved.trusted, isTrue);
        }
      });
    }

    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    final transport = Transport();
    addTearDown(transport.close);
    Future<void> trigger(String action) async {
      expect(Uri.parse(Transport.origin).host, '127.0.0.1');
      await transport.send('POST', '/fixture/$fixture/$action');
    }

    app.main();
    await settle();
    final kid = fixture + 2;
    Future<void> refresh() async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle();
    }

    Future<void> wait(String label) async {
      for (
        var i = 0;
        i < 50 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 200));
      }
      expect(
        find.textContaining(label),
        findsWidgets,
        reason: t
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(','),
      );
    }

    final cold = const bool.fromEnvironment('READ_BACK');
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
    }
    await refresh();
    await wait('我的一天');
    await tap(find.text('我的一天'));
    Future<List<Object>> visible() => accountStorage.authenticated(
      (api, token) async => <Object>[
        (await api.timelineBoard(token)).toJson(),
        (await api.todoBoard(token)).toJson(),
        (await api.weekendBoard(token)).toJson(),
        (await api.privateRecordIndex(token)).toJson(),
      ],
    );
    final baseline = await visible();
    final todos = await todoReminders(pendingOnly: true);
    final courses = await coursePending();
    Future<void> unchanged() async {
      expect(await visible(), baseline);
      expect(await todoReminders(pendingOnly: true), todos);
      expect(await coursePending(), courses);
      await trigger('after');
    }

    if (!cold) await trigger('before');
    await tap(find.text('我的目标'));
    await wait('添加目标');
    if (!cold) {
      await tap(find.text('添加目标'));
      await t.enterText(find.byType(TextField).first, '练习小提琴');
      await tap(find.text('保存目标'));
      await wait('练习小提琴');
      await unchanged();
      await tap(find.text('修改'));
      await t.enterText(find.byType(TextField).first, '练习星河曲');
      await t.enterText(find.byType(TextField).last, '已练七段');
      await tap(find.text('保存目标'));
      await wait('已练七段');
      await tap(find.text('暂停'));
      await wait('已暂停');
      await unchanged();
      return;
    }
    await wait('练习星河曲');
    await wait('已练七段');
    await wait('已暂停');
    await tap(find.text('继续'));
    await tap(find.text('完成目标'));
    await wait('已完成');
    await tap(find.text('重新开始'));
    await wait('进行中');
    await unchanged();
    await back();
    await back();
    final owner = (await accountStorage.diaryOwner())!;
    void privateCheck() {
      for (final word in ['星河曲', '已练七段', '进行中', '我的目标']) {
        expect(find.textContaining(word), findsNothing);
      }
    }

    Future<void> weekend() async {
      await tap(find.text('时光').last);
      await tap(find.text('全部分类'));
      await tap(find.text('待办'));
      await tap(find.text('一起安排周末'));
      privateCheck();
    }

    await weekend();
    await tap(find.text('去图书馆'));
    await tap(find.textContaining('家人${fixture + 1} · YY'));
    await tap(
      find
          .textContaining(
            RegExp(r'^20[0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:00$'),
          )
          .first,
    );
    await tap(find.text('确认邀请'));
    await wait('等待确认');
    await back();
    await tap(find.text('时光').last);
    await tap(find.byTooltip('更多时光选项'));
    await tap(find.text('专注与学习回顾'));
    await tap(find.widgetWithText(ChoiceChip, '兴趣'));
    await t.enterText(find.byKey(const ValueKey('focusGoal')), '画云');
    await tap(find.text('开始专注'));
    await t.pump(const Duration(seconds: 2));
    await tap(find.text('完成'));
    await tap(find.text('选这一段').first);
    privateCheck();
    await tap(find.text('家人${fixture + 1}'));
    await tap(find.text('仅分享给 家人${fixture + 1}'));
    await back();
    await logout();
    for (final n in [fixture + 1, fixture + 3]) {
      await login(n);
      await trust(n);
      await refresh();
      privateCheck();
      await expectLater(
        accountStorage.personalGoals(
          owner,
          IdentityRepository.sessionRevision.value,
          IdentityRepository.receiptScope.value,
        ),
        throwsA(
          isA<ApiFailure>().having((e) => e.code, "code", "session_changed"),
        ),
      );
      await tap(find.byTooltip('提醒与免打扰'));
      await wait('到期');
      privateCheck();
      await back();
      await weekend();
      if (n == fixture + 1) {
        await tap(find.text('接受邀请'));
        await wait('已约好');
      } else {
        await wait('还没有共同待办');
      }
      privateCheck();
      await back();
      await tap(find.text('时光').last);
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('作品分享'));
      await wait(n == fixture + 1 ? '小船' : '纸鹤');
      expect(
        find.text('兴趣 · 画云'),
        n == fixture + 1 ? findsOneWidget : findsNothing,
      );
      privateCheck();
      await back();
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('AI 检索往事'));
      final adult = (await accountStorage.diaryOwner())!;
      await diaryRows(
        adult,
        append: {
          'author': adult,
          'body': '散步遇见白鹭',
          'kind': '日记',
          'subject': '自己',
          'time': '2026-12-23T09:00:00',
          'date': false,
          'backup': false,
        },
      );
      await t.enterText(find.byType(TextField), '白鹭');
      await tap(find.text('本机查找'));
      await wait('散步遇见白鹭');
      await t.enterText(find.byType(TextField), '星河');
      await tap(find.text('本机查找'));
      await wait('没有可靠记录');
      privateCheck();
      await back();
      await logout();
    }

    await login(kid);
    await trust(kid);
    await refresh();
    final real = await accountStorage.personalGoals(
      owner,
      IdentityRepository.sessionRevision.value,
      IdentityRepository.receiptScope.value,
    );
    expect(real.single.title, '练习星河曲');
    expect(real.single.status, '进行中');
    // Inject only the order of delivery and the scope change.
    for (final scope in [
      IdentityRepository.receiptScope,
      IdentityRepository.sessionRevision,
    ]) {
      final gate = _HeldRead();
      await t.pumpWidget(
        MaterialApp(home: Goals(gate, owner, key: UniqueKey())),
      );
      await t.pump();
      scope.value++;
      gate.reply.complete(real);
      await settle();
      expect(find.textContaining('视角已变化'), findsOneWidget);
      expect(find.textContaining('星河曲'), findsNothing);
      expect(find.textContaining('七段'), findsNothing);
    }
  });
}

class _HeldRead extends Fake implements IdentityRepository {
  final reply = Completer<List<Goal>>();
  @override
  Future<List<Goal>> personalGoals(
    String owner,
    int revision,
    int scope, {
    List<Goal>? previous,
    List<Goal>? save,
  }) => reply.future;
}
