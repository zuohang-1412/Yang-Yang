import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('公开经验治理', (t) async {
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
      await click('公开经验治理');
    }

    Future<void> change(int offset) async {
      await back();
      await logout();
      await enter(offset);
    }

    Future<void> confirm(String a, String reason) async {
      await click(a);
      await click('确认 · $reason');
    }

    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(1);
      await confirm('举报', '内容不实');
      await confirm('投诉', '隐私侵权');
      await confirm('屏蔽', '个人偏好');
      expect(find.text('当前不可访问'), findsOneWidget);
    } else {
      await click('我的');
      await click('公开经验治理');
      expect(find.textContaining('已屏蔽'), findsOneWidget);
      await change(2);
      expect(find.textContaining('木勺'), findsOneWidget);
      await confirm('下架', '违反社区规则');
      await change(0);
      expect(find.textContaining('举报'), findsNothing);
      await confirm('申诉', '本人申请');
      await change(2);
      await confirm('通过', '复核无违规');
      await confirm('封禁', '违反社区规则');
      await click('话题 T102');
      expect(find.text('当前不可访问'), findsOneWidget);
      await click('评价 R103');
      expect(find.textContaining('杯垫'), findsOneWidget);
      await change(0);
      await confirm('撤回', '本人申请');
      await confirm('删除', '本人申请');
      expect(find.textContaining('作者 · 删除'), findsOneWidget);
      await change(3);
      expect(find.text('当前不可访问'), findsOneWidget);
      await back();
      await logout();
    }
  });
}
