import 'package:yangyang/features/reminders.dart' show todoReminders;
import 'package:yangyang/features/course_schedule.dart' show coursePending;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人心情和日常习惯', (t) async {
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
    await wait('心情与习惯');
    await tap(find.text('心情与习惯'));
    await wait('轻松');
    if (!cold) {
      await trigger('before');
      final todos = await todoReminders(pendingOnly: true);
      final courses = await coursePending();
      await tap(find.text('学习目标'));
      await tap(find.text('取消'));
      await tap(find.text('学习目标'));
      await t.enterText(find.byType(TextField).last, '99');
      await refresh();
      expect(find.text('99'), findsNothing);
      await wait('轻松');
      await tap(find.widgetWithText(ChoiceChip, '轻松'));
      await tap(find.widgetWithText(ChoiceChip, '轻松'));
      for (final entry in {
        '学习目标': '40',
        '阅读实际': '12',
        '运动目标': '25',
        '运动实际': '18',
      }.entries) {
        await tap(find.text(entry.key));
        await t.enterText(find.byType(TextField).last, entry.value);
        await tap(find.text('保存'));
        await wait('${entry.key} · ${entry.value} 分钟');
      }
      expect(await todoReminders(pendingOnly: true), todos);
      expect(await coursePending(), courses);
      await trigger('after');
    }
    await wait('心情 · 轻松');
    await wait('运动实际 · 18 分钟');
    await tap(find.byTooltip('前一天'));
    await wait('运动实际');
    expect(find.text('心情 · 轻松'), findsNothing);
    await tap(find.byTooltip('后一天'));
    await wait('心情 · 轻松');
    await trigger('offline');
    await tap(find.byTooltip('重新核对'));
    await wait('请联网核对');
    expect(find.text('心情 · 轻松'), findsNothing);
    await trigger('online');
    await tap(find.textContaining('请联网核对'));
    await wait('心情 · 轻松');
    await back();
    for (final entry in {
      '学习计划': '课程与课次',
      '安排一次阅读': '书名',
      '家务和零花钱': '我的零花钱',
      '私人日记': '新建记录',
    }.entries) {
      await tap(find.text(entry.key));
      await wait(entry.value);
      await back();
    }
    await back();
    if (!cold) return;
    await trigger('age18');
    await refresh();
    await wait('普通模式');
    await tap(find.text('我的一天'));
    await tap(find.text('心情与习惯'));
    await wait('心情 · 轻松');
    await trigger('late');
    await t.tap(find.byTooltip('重新核对'));
    await t.pump(const Duration(milliseconds: 350));
    await trigger('untrust');
    await trigger('online');
    await refresh();
    await wait('请联网核对');
    await t.pump(const Duration(seconds: 6));
    expect(find.text('心情 · 轻松'), findsNothing);
    await back();
    await back();
    await logout();
    await login(fixture + 1);
    expect(find.text('我的一天'), findsNothing);
    expect(find.textContaining('轻松'), findsNothing);
  });
}
