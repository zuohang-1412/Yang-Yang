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
  testWidgets('本人对照练习，只发露营邀请', (t) async {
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

    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
    }
    Future<void> goals() async {
      await refresh();
      await wait('我的一天');
      await tap(find.text('我的一天'));
      await tap(find.text('我的目标'));
      await wait('添加目标');
    }

    await goals();
    const title = '吉他私人偏好';
    var day = DateTime.now().toUtc().add(const Duration(hours: 8));
    do {
      day = day.add(const Duration(days: 1));
    } while (day.weekday < 6);
    final date = day.toString().substring(0, 10);
    if (cold) {
      await wait(title);
      await wait('第三段');
      await wait('$date 12:00');
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile).last).value,
        isFalse,
      );
      return;
    }
    await tap(find.text('添加目标'));
    await t.enterText(find.byType(TextField).first, title);
    await t.enterText(find.byType(TextField).last, '第三段');
    await tap(find.text('保存目标'));
    await wait(title);
    Future<void> time(String from, String to) async {
      await t.enterText(
        find.byType(TextField).at(find.byType(TextField).evaluate().length - 2),
        '$date $from',
      );
      await t.enterText(find.byType(TextField).last, '$date $to');
      await tap(find.text('保存私人时段'));
      await wait('目标提醒');
    }

    await tap(find.text('安排时间'));
    await time('09:00', '11:00');
    await tap(find.text('目标提醒'));
    await wait('目标提醒');
    expect(
      t.widget<SwitchListTile>(find.byType(SwitchListTile).last).value,
      isTrue,
    );
    await back();
    await back();
    final owner = (await accountStorage.diaryOwner())!;
    Future<void> open() async {
      await tap(find.text('时光').last);
      await tap(find.text('全部分类'));
      await tap(find.text('待办'));
      await tap(find.text('一起安排周末'));
    }

    Future<void> compare() async {
      await wait('露营');
      await tap(find.text('露营'));
      await tap(find.textContaining('家人${fixture + 1} · YY'));
      await tap(find.widgetWithText(OutlinedButton, '$date 10:00'));
      await tap(find.text('仅本机对照我的目标'));
      await wait('对照 · $title');
      await tap(find.text('对照 · $title'));
    }

    await open();
    await compare();
    await wait('与活动时段重叠');
    await tap(find.text('手动调整时间'));
    await time('12:00', '13:00');
    await wait('与活动时段不重叠');
    await tap(find.text('目标提醒'));
    await wait('目标提醒');
    await tap(find.text('确认邀请'));
    await wait('露营 · 等待确认');
    await tap(find.text('取消整个安排'));
    await tap(find.text('确认取消'));
    await wait('露营 · 已取消');
    await compare();
    await wait('与活动时段不重叠');
    await tap(find.text('确认邀请'));
    await wait('露营 · 等待确认');
    await back();
    await logout();
    await login(fixture + 1);
    await trust(fixture + 1);
    await refresh();
    await expectLater(
      accountStorage.personalGoals(
        owner,
        IdentityRepository.sessionRevision.value,
        IdentityRepository.receiptScope.value,
      ),
      throwsA(isA<ApiFailure>()),
    );
    await open();
    await wait('露营 · 等待确认');
    for (final word in [title, '第三段', '重叠', '目标提醒', '露营 · 已约好', '13:00']) {
      expect(find.textContaining(word), findsNothing);
    }
    await tap(find.text('接受邀请'));
    await wait('露营 · 已约好');
    await back();
    await logout();
    await login(kid);
    await trust(kid);
    await refresh();
    await open();
    await wait('露营 · 已约好');
    await compare();
    await wait('与活动时段不重叠');
    final prior = await accountStorage.authenticated(
      (a, t) => a.weekendBoard(t),
    );
    await trigger('end');
    await tap(find.text('刷新共同待办'));
    await wait('还没有共同待办');
    expect(find.textContaining(title), findsNothing);
    expect(find.text('与活动时段不重叠'), findsNothing);
    expect(find.text('确认邀请'), findsNothing);
    final old = prior.tasks.last;
    await expectLater(
      accountStorage.authenticated(
        (a, t) => a.changeWeekend(
          WeekendChange(
            task: old.task,
            peer: old.peer,
            wish: old.wish,
            start: old.start,
            action: 'cancel',
            revision: old.revision,
          ),
          t,
        ),
      ),
      throwsA(isA<ApiFailure>()),
    );
    await back();
    await logout();
    await login(kid);
    await trust(kid);
    await goals();
    await wait(title);
    await wait('第三段');
    await wait('$date 12:00');
  });
}
