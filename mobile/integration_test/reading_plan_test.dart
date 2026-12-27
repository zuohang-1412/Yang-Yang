import 'package:uuid/uuid.dart';
import 'package:yangyang/features/reading_plan.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本人选择阅读时段与冷启', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9997));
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

    Future<void> open() async {
      await tap(find.text('时光').last);
      await tap(find.text('全部分类'));
      await tap(find.text("待办"));
      await tap(find.text("安排一次阅读"));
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
    Future<void> change(int n) async {
      await back();
      await logout();
      await login(n);
      await trust(n);
      await open();
    }

    final day = stamp(beijingNow().add(const Duration(days: 1)))
        .substring(0, 10);
    Future<void> course(int h) async {
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(
        owner,
        (api, token) => api.addSemester(
          Semester(
            operation: const Uuid().v4(),
            course: '',
            title: '画画',
            first: '$day $h:00',
            end: day,
          ),
          token,
        ),
      );
    }

    Future<void> select() async {
      await tap(find.text('纸船').last);
      await tap(find.text('使用我的个人课表'));
    }

    Future<void> manual(String time) async {
      await t.enterText(find.byType(TextField).last, '$day $time');
      await tap(find.text('核对手填时间'));
    }

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      await course(18);
      await open();
      await t.enterText(find.byType(TextField).first, '纸船');
      await t.enterText(find.byType(TextField).at(1), '8');
      await tap(find.text('记一次自读'));
      await select();
      expect(find.text('$day 18:00 · 画画'), findsOneWidget);
      await tap(find.text('$day 19:00'));
      await tap(find.text('取消选择'));
      expect(find.text('确认安排'), findsNothing);
      await select();
      await tap(find.text('$day 19:00'));
      await course(19);
      await course(20);
      await settle();
      if (find.text('确认安排').evaluate().isNotEmpty) {
        await t.ensureVisible(find.text('确认安排'));
        await t.tap(find.text('确认安排'));
        await settle();
      }
      if (find.text('重新核对').evaluate().isNotEmpty) await tap(find.text('重新核对'));
      expect(find.text('纸船'), findsOneWidget);
      await select();
      expect(find.textContaining('明晚没有'), findsOneWidget);
      await manual('18:15');
      expect(find.text('确认安排'), findsNothing);
      await manual('17:40');
      await trigger('lose');
      await tap(find.text('确认安排'));
      await tap(find.text('原编号重试'));
      expect(find.text('$day 17:40 · 20 分钟'), findsOneWidget);
      return;
    }
    await open();
    expect(find.text('$day 17:40 · 20 分钟'), findsOneWidget);
    await select();
    await manual('16:00');
    await trigger('revoke');
    for (var i = 0; i < 30 && find.text('确认安排').evaluate().isNotEmpty; i++) {
      await settle();
    }
    expect(find.text('资料有变化，请重新选择'), findsOneWidget);
    expect(find.text('确认安排'), findsNothing);
    expect(find.text('$day 16:00 · 20 分钟'), findsNothing);
    expect(find.text('$day 17:40 · 20 分钟'), findsOneWidget);
    await change(fixture + 1);
    expect(find.text('纸船'), findsNothing);
    expect(find.text('重新核对'), findsOneWidget);
  });
}
