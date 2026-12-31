import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('不同账号逐版授权与撤回', (t) async {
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
    final n = fixture + (phase.isEven ? 1 : 0);
    if (phase <= 2 && find.text('手机号登录').evaluate().isNotEmpty) {
      await login(n);
      await trust(n);
    }
    await tap(find.text('家庭书架'));
    Future<void> enter(int i, String text) async {
      final f = find.byType(TextField).at(i);
      await t.ensureVisible(f);
      await t.enterText(f, text);
      await settle();
    }

    if (phase == 1) {
      await tap(find.text('登记新书'));
      for (final edition in ['甲', '乙']) {
        final values = ['星星', '小岛', '中文', 'A', edition];
        for (int i = 0; i < 5; i++) {
          await enter(i, values[i]);
        }
        if (edition == '乙') {
          await tap(find.text('接着读'));
          await tap(find.text('放弃本次填写'));
          await tap(find.text('登记新书'));
          await t.pump(const Duration(seconds: 3));
          await settle();
          expect(find.text('乙'), findsOneWidget);
        }
        await tap(find.text('入架（未读）'));
        expect(find.textContaining('纸书 · 中文 · A · $edition'), findsOneWidget);
        if (edition == '甲') {
          await tap(find.text('接着读'));
          await enter(0, '山');
          await enter(1, '18');
          await enter(2, '私密为什么');
          await tap(find.text('记共读'));
          await tap(find.textContaining('授权接读 ·'));
          expect(find.textContaining('撤回接读 ·'), findsOneWidget);
          await tap(find.text('登记新书'));
        }
      }
    } else if (phase == 2) {
      expect(find.textContaining('私密为什么'), findsNothing);
      expect(find.textContaining('纸书 · 中文 · A · 乙'), findsNothing);
      expect(find.textContaining('第 18 页'), findsOneWidget);
      await tap(find.text('接着读'));
      await enter(0, '水');
      await enter(1, '4');
      await enter(2, '接读人提问');
      await tap(find.text('记自读'));
      expect(find.textContaining('第 4 页 · 共读 1 次 · 自读 1 次'), findsOneWidget);
      debugPrint('等候另一账号撤回');
      for (int i = 0; i < 150 && find.text('暂无书目').evaluate().isEmpty; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(find.text('暂无书目'), findsOneWidget);
      expect(find.textContaining('接读人提问'), findsNothing);
      await tap(find.byTooltip('刷新书架'));
      expect(find.text('暂无书目'), findsOneWidget);
    } else if (phase == 3) {
      expect(find.textContaining('第 4 页 · 共读 1 次 · 自读 1 次'), findsOneWidget);
      expect(find.textContaining('接读人提问'), findsNothing);
      await tap(find.textContaining('撤回接读 ·'));
      expect(find.textContaining('撤回接读 ·'), findsNothing);
    } else {
      expect(find.text('暂无书目'), findsOneWidget);
      expect(find.textContaining('小岛'), findsNothing);
    }
  });
}
