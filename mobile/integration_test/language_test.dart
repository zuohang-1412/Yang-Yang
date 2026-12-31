import 'dart:io';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('语言进度双线接续', (t) async {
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
    Future<void> click(String label) => tap(find.text(label));
    Future<void> inject(String action) async {
      final http = HttpClient();
      try {
        final req = await http.postUrl(
          Uri.parse('${Transport.origin}/fixture/$action'),
        );
        final res = await req.close();
        expect(res.statusCode, 200);
        await res.drain<void>();
      } finally {
        http.close(force: true);
      }
    }

    Future<void> logout() async {
      await t.binding.handlePopRoute();
      await settle();
      await click('我的');
      await click('退出此设备');
      await click('确认退出');
    }

    Future<void> open(int n) async {
      await login(n);
      await trust(n);
      await click('语言进度');
    }

    Future<void> enter(int i, String text) async {
      final f = find.byKey(ValueKey('course$i'));
      await t.ensureVisible(f);
      await t.enterText(f, text);
      await settle();
    }

    const mainLine = '英语 · 小小英语 · 主线';
    const sounds = '英语 · 小小英语 · 拼读';
    const second = '英语 · 第二册 · 主线';
    for (
      int i = 0;
      i < 60 &&
          find.text('手机号登录').evaluate().isEmpty &&
          find.text('我的').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 200));
    }
    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await click('退出此设备');
        await click('确认退出');
      }
      await open(fixture);
      await click('豆豆');
      for (final line in [mainLine, sounds, second]) {
        if (line == sounds) await click('自然拼读');
        await enter(0, '英语');
        await enter(1, line == second ? '第二册' : '小小英语');
        await enter(2, '1');
        await enter(3, line == mainLine ? '3' : '2');
        if (line == sounds) await enter(4, 'sh');
        if (line == mainLine) await enter(5, '主动说过');
        if (line == second) await inject('fail');
        await click('保存进度');
        if (line == second) {
          await click('重试');
          await click('豆豆');
        }
        expect(find.text(line), findsOneWidget);
      }
      await click(second);
      await click(mainLine);
      expect(find.text('3'), findsOneWidget);
      await click('芽芽');
      expect(find.text(mainLine), findsNothing);
      return;
    }
    await click('语言进度');
    await click('豆豆');
    expect(find.text(second), findsOneWidget);
    expect(find.textContaining('字母音 sh'), findsOneWidget);
    await click(mainLine);
    expect(find.text('主动说过'), findsOneWidget);
    await logout();
    await open(fixture + 1);
    await click('豆豆');
    await click(sounds);
    expect(find.text('sh'), findsOneWidget);
    await click(mainLine);
    expect(find.text('主动说过'), findsNothing);
    await enter(3, '4');
    await click('保存进度');
    expect(find.text('第 1 级 · 第 4 单元'), findsOneWidget);
    await click(sounds);
    final owner = (await accountStorage.diaryOwner())!;
    final board = await accountStorage.authenticatedOwner(
      owner,
      (api, t) => api.languageProgress(t),
    );
    await inject(board.children.single.authorization);
    await t.pump(const Duration(seconds: 6));
    await settle();
    expect(find.text(mainLine), findsNothing);
    await logout();
    await open(fixture + 2);
    expect(find.text('暂无可代管的孩子'), findsOneWidget);
    await logout();
    await open(fixture);
    await click('豆豆');
    await click(mainLine);
    expect(find.text('4'), findsOneWidget);
    expect(find.text('主动说过'), findsOneWidget);
    await logout();
  });
}
