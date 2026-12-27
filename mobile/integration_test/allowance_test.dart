import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('家务双方确认与本人零花钱', (t) async {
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

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await login(fixture + 1);
      await trust(fixture + 1);
      await open();
      await offer('扫地', '豆豆');
      await change(kid);
      await tap(find.text('拒绝家务'));
      await offer('浇花', '家人${fixture + 1}');
      await change(fixture + 1);
      expect(find.text('扫地 · 已拒绝'), findsOneWidget);
      await tap(find.text('接受家务'));
      await change(kid);
      await tap(find.text('我做完了'));
      expect(find.text('我的零花钱 · 0.00 元'), findsOneWidget);
      await change(fixture + 1);
      await tap(find.text('确认完成'));
      expect(find.text('我的零花钱 · 0.00 元'), findsOneWidget);
      await change(kid);
      expect(find.text('浇花 · 已完成'), findsOneWidget);
      await record('测试', '1.234', '收入');
      expect(find.textContaining('最多两位小数'), findsOneWidget);
      await trigger('lost');
      await record('红包', '10.01', '收入');
      await tap(find.text('按原请求重试'));
      await record('笔', '0.12', '支出');
      await record('书', '22', '储蓄愿望');
      expect(find.text('我的零花钱 · 9.89 元'), findsOneWidget);
      return;
    }
    await open();
    expect(find.text('我的零花钱 · 9.89 元'), findsOneWidget);
    expect(find.text('储蓄愿望 · 书'), findsOneWidget);
    await trigger('delay');
    await t.ensureVisible(find.text('重新核对'));
    await t.tap(find.text('重新核对'));
    await t.pump(const Duration(milliseconds: 200));
    await change(fixture + 1);
    expect(find.text('储蓄愿望 · 书'), findsNothing);
    await trigger('expire');
    await tap(find.text('重新核对'));
    expect(find.text('浇花 · 已完成'), findsNothing);
    await change(kid);
    expect(find.text('我的零花钱 · 9.89 元'), findsOneWidget);
    expect(find.text('浇花 · 已完成'), findsNothing);
    await change(fixture + 10);
    expect(find.text('我的零花钱 · 0.00 元'), findsOneWidget);
    expect(find.text('储蓄愿望 · 书'), findsNothing);
  });
}
