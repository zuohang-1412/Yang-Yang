import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('成长奖励与逐枚分享年度回忆', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9996));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 180));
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
      await tap(find.text("家务和零花钱"));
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

    Future<void> offer(String title, String name) async {
      await t.enterText(find.byType(TextField).first, title);
      await tap(find.textContaining(' · $name · ').first);
    }

    Future<void> record(String name, String amount, String type) async {
      await t.enterText(find.byType(TextField).at(1), name);
      await t.enterText(find.byType(TextField).at(2), amount);
      await tap(find.text('记$type'));
    }

    Future<void> click(String label) => tap(find.text(label));
    void has(String label) => expect(find.text(label), findsOneWidget);
    void absent(String label) => expect(find.text(label), findsNothing);
    Future<void> share(String title) async {
      await tap(
        find.descendant(
          of: find
              .ancestor(
                of: find.text('可收录 · $title'),
                matching: find.byType(Card),
              )
              .first,
          matching: find.text('收录家务勋章'),
        ),
      );
      await click('预览分享');
      await click('确认分享这一项');
      has('已分享 · $title');
    }

    Future<void> focus({bool start = false, bool revoke = false}) async {
      await back();
      await tap(find.text('时光').last);
      await tap(find.byTooltip('更多时光选项'));
      await click('专注与学习回顾');
      if (start) {
        await tap(find.widgetWithText(ChoiceChip, '作业'));
        await t.enterText(find.byKey(const ValueKey('focusGoal')), '口算');
        await click('开始专注');
        await click('完成');
      }
      if (revoke) {
        await click('撤回');
      } else {
        await click('选这一段');
        await click('家人${fixture + 1}');
        await click('仅分享给 家人${fixture + 1}');
      }
      await back();
      await open();
    }

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await login(fixture + 1);
      await trust(fixture + 1);
      await open();
      await offer('扫地', '豆豆');
      await change(kid);
      await click('拒绝家务');
      await record('红包', '10.01', '收入');
      has('我的零花钱 · 10.01 元');
      await change(fixture + 1);
      has('扫地 · 已拒绝');
      await offer('浇花', '豆豆');
      await change(kid);
      await click('接受家务');
      await click('我做完了');
      has('我的成长星 · 0 颗');
      await change(fixture + 1);
      await trigger('lost');
      await click('确认完成');
      await click('按原请求重试');
      await change(kid);
      has('我的成长星 · 1 颗');
      has('家务勋章 · 1 枚');
      has('我的零花钱 · 10.01 元');
      await trigger('samples');
      await click('重新核对');
      has('老任务 · 已完成');
      absent('可收录 · 老任务');
      absent('可收录 · 去年');
      final year = DateTime.now().year;
      await click('${year - 1} 年');
      has('可收录 · 去年');
      absent('可收录 · 浇花');
      await click('$year 年');
      await tap(find.text('收录家务勋章').first);
      await click('预览分享');
      await click('取消预览');
      await change(fixture + 1);
      has('暂无可查看的年度素材');
      await change(kid);
      await click('移出年度回忆');
      await share('浇花');
      await share('洗碗');
      await focus(start: true);
      await click('收录专注');
      await click('预览分享');
      await click('确认分享这一项');
      has('已分享 · 作业 · 口算');
      return;
    }
    await open();
    has('已分享 · 洗碗');
    has('已分享 · 浇花');
    await change(fixture + 1);
    has('收到 · 洗碗');
    has('收到 · 浇花');
    has('收到 · 作业 · 口算');
    await change(kid);
    await focus(revoke: true);
    absent('已分享 · 作业 · 口算');
    absent('可收录 · 作业 · 口算');
    has('已分享 · 浇花');
    await change(fixture + 1);
    absent('收到 · 作业 · 口算');
    has('收到 · 浇花');
    await change(kid);
    await focus();
    has('可收录 · 作业 · 口算');
    await tap(find.text('移出年度回忆').first);
    has('可收录 · 洗碗');
    has('已分享 · 浇花');
    await change(fixture + 1);
    absent('收到 · 洗碗');
    has('收到 · 浇花');
    await change(kid);
    await click('收录家务勋章');
    await click('预览分享');
    await trigger('expire');
    await click('确认分享这一项');
    absent('已分享 · 洗碗');
    await click('重新核对');
    has('暂无可查看的年度素材');
    await trigger('restore');
    await click('重新核对');
    has('可收录 · 浇花');
    has('可收录 · 洗碗');
    await trigger('delay');
    await t.ensureVisible(find.text('重新核对'));
    await t.tap(find.text('重新核对'));
    await t.pump(const Duration(milliseconds: 200));
    await change(fixture + 3);
    await t.pump(const Duration(seconds: 6));
    has('我的成长星 · 0 颗');
    absent('可收录 · 浇花');
    await change(fixture + 1);
    has('暂无可查看的年度素材');
  });
}
