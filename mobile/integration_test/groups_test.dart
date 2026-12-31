import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('兴趣小组', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(serverRecordsEnabled, isTrue);
    expect(fixture, inInclusiveRange(1000, 9997));
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    Future<void> settle() async {
      await t.pump(const Duration(milliseconds: 220));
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
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      final target = chip.evaluate().isEmpty ? f : chip;
      await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
      await settle();
      await t.tap(target);
      await settle();
    }

    Future<void> login(int n) async {
      await t.enterText(find.byType(TextField).first, '1390000$n');
      await t.enterText(find.byType(TextField).at(1), 'fictional-test-$n');
      await tap(find.text('登录'));
      expect(find.byTooltip('个人空间'), findsOneWidget);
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

    const phase = int.fromEnvironment('PHASE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    app.main();
    for (
      var i = 0;
      i < 100 &&
          find.text('手机号登录').evaluate().isEmpty &&
          find.text('我的').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await settle();
    Future<void> click(String label) => tap(find.text(label));
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    Future<void> logout() async {
      await click('退出此设备');
      await click('确认退出');
    }

    Future<void> enter(int offset) async {
      await login(fixture + offset);
      await trust(fixture + offset);
      await click('我的');
      await click('兴趣小组');
    }

    Future<void> see(String label) async {
      for (
        var i = 0;
        i < 140 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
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

    Future<void> change(int n) async {
      await back();
      await logout();
      await enter(n);
    }

    Future<void> perform(String group, String label, String expected) async {
      final f = find.byWidgetPredicate(
        (w) =>
            w is TextButton &&
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('$group/$label/'),
      );
      for (var i = 0; i < 100 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await tap(f);
      if (['退出小组', '删除', '撤回'].contains(label)) {
        await click('确认$label');
      }
      await see(expected);
    }

    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(0);
      await perform('阅读组', '邀请 cm_sky', '取消邀请');
      await perform('园艺组', '邀请 cm_sky', '园艺组');
      await change(2);
      await perform('阅读组', '审核通过', '一起读海岛');
      await perform('园艺组', '审核通过', '一起种薄荷');
      await change(0);
      await perform('阅读组', '置顶', '置顶 ·');
      await perform('园艺组', '置顶', '一起种薄荷');
      await change(1);
      await see('待回应');
      expect(find.textContaining('海岛'), findsNothing);
      await perform('园艺组', '拒绝', '阅读组');
      await perform('阅读组', '接受', '一起读海岛');
      expect(find.textContaining('薄荷'), findsNothing);
    } else {
      await click('我的');
      await click('兴趣小组');
      await see('一起读海岛');
      expect(find.text('取消置顶'), findsNothing);
      await perform('阅读组', '举报', '举报已受理');
      await perform('阅读组', '投诉', '投诉已受理');
      await perform('阅读组', '屏蔽', '取消屏蔽');
      expect(find.textContaining('海岛'), findsNothing);
      await perform('阅读组', '退出小组', '暂无小组');
      await change(2);
      await see('待处理');
      await perform('阅读组', '下架', '周末计划 · 下架');
      await perform('阅读组', '删除', '园艺组');
      await change(3);
      await perform('园艺组', '撤回', '园艺组');
      expect(find.textContaining('薄荷'), findsNothing);
      await back();
      await logout();
    }
  });
}
