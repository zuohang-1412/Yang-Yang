import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('专注计时跨启动与单段授权', (t) async {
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

    Future<void> open({bool parent = false}) async {
      await tap(find.text('时光').last);
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text(parent ? '作品分享' : '专注与学习回顾'));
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
    Future<void> start(String category, String goal) async {
      await tap(find.widgetWithText(ChoiceChip, category));
      await t.enterText(find.byKey(const ValueKey('focusGoal')), goal);
      await tap(find.text('开始专注'));
      expect(find.text('$category · $goal'), findsOneWidget);
    }

    Future<FocusBoard> clock() async => accountStorage.authenticatedOwner(
      (await accountStorage.diaryOwner())!,
      (api, token) => api.focusBoard(token),
    );
    Future<void> background() async {
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(find.textContaining('小树'), findsNothing);
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      await t.pump();
      expect(find.textContaining('小树'), findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle();
    }

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await login(kid);
      await trust(kid);
      await open();
      await start('阅读', '小树的秘密');
      await tap(find.text('暂停'));
      final paused = (await clock()).items.single.elapsed;
      await trigger('delay');
      await t.tap(find.byTooltip('刷新专注'));
      await t.pump(const Duration(milliseconds: 200));
      await background();
      expect((await clock()).items.single.elapsed, paused);
      await tap(find.text('继续'));
      await background();
      expect(
        (await clock()).items.single.elapsed,
        greaterThanOrEqualTo(paused + 2000),
      );
      await tap(find.text('未完成'));
      expect(find.text('选这一段'), findsNothing);
      await start('作业', '口算');
      await tap(find.text('完成'));
      await start('兴趣', '画云');
      await tap(find.text('暂停'));
      return;
    }
    await open();
    expect(find.text('兴趣 · 画云'), findsOneWidget);
    await tap(find.text('继续'));
    await tap(find.text('完成'));
    await tap(find.text('选这一段').first);
    for (final text in ['口算', '小树', '未完成', '累计']) {
      expect(find.textContaining(text), findsNothing);
    }
    await tap(find.text('家人$fixture'));
    await tap(find.text('取消分享'));
    expect((await clock()).items.any((i) => i.granted), isFalse);
    await tap(find.text('选这一段').first);
    await tap(find.text('家人$fixture'));
    await tap(find.text('仅分享给 家人$fixture'));
    expect((await clock()).items.last.granted, isTrue);
    await back();
    await logout();
    var withdrawn = false;
    for (final n in [fixture + 1, fixture, kid, fixture]) {
      await login(n);
      await trust(n);
      await open(parent: n != kid);
      if (n == kid) {
        await trigger('lost');
        await tap(find.text('撤回'));
        await tap(find.text('重试上次操作'));
        expect((await clock()).items.last.granted, isFalse);
        withdrawn = true;
      } else {
        expect(
          find.text('兴趣 · 画云'),
          n == fixture && !withdrawn ? findsOneWidget : findsNothing,
        );
        for (final text in ['口算', '小树', '未完成', '累计']) {
          expect(find.textContaining(text), findsNothing);
        }
      }
      await back();
      await logout();
    }
  });
}
