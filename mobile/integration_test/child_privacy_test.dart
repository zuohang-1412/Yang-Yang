import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('儿童隐私设置逐项撤回', (t) async {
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
      await tap(find.text("儿童隐私设置"));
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

    Future<void> click(String label) => tap(find.text(label));
    void has(String label) => expect(find.text(label), findsOneWidget);
    void absent(String label) => expect(find.text(label), findsNothing);
    Future<void> request(String name) => tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('日记作品 · $name'),
          matching: find.byType(Card),
        ),
        matching: find.text('申请撤回'),
      ),
    );
    const boat = '日记作品 · 小船', star = '日记作品 · 星星', kite = '日记作品 · 风筝';
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await login(kid);
      await trust(kid);
      final owner = (await accountStorage.diaryOwner())!;
      expect(
        await accountStorage.authenticatedOwner(
          owner,
          (api, t) async => (await api.chatEligibility(t)).eligible,
        ),
        isFalse,
      );
      await open();
      has(boat);
      has(star);
      has(kite);
      await request('小船');
      await click('取消');
      await request('小船');
      await trigger('lost');
      await click('确认撤回');
      await click('按原请求重试');
      await click('重新核对');
      absent(boat);
      has(star);
      has(kite);
      return;
    }
    await open();
    absent(boat);
    has(star);
    has(kite);
    await change(fixture + 1);
    has(star);
    absent(kite);
    absent(boat);
    expect(find.textContaining('私人日记'), findsNothing);
    expect(find.text("申请撤回"), findsOneWidget);
    expect(find.textContaining("私人提问内容"), findsNothing);
    await request('星星');
    await trigger('expire');
    await click('确认撤回');
    await click('重新核对');
    has('暂无有效分享');
    await change(kid);
    absent(star);
    has(kite);
    await request('纸鹤');
    has('确认撤回');
    await trigger('withdraw');
    await t.pump(const Duration(seconds: 6));
    await settle();
    absent('日记作品 · 纸鹤');
    absent('确认撤回');
    has(kite);
    await trigger('delay');
    await t.ensureVisible(find.text('重新核对'));
    await t.tap(find.text('重新核对'));
    await t.pump(const Duration(milliseconds: 200));
    await change(fixture + 1);
    await t.pump(const Duration(seconds: 6));
    has('暂无有效分享');
    absent(kite);
    await change(fixture + 3);
    has(kite);
    absent(star);
    await request('风筝');
    await click('确认撤回');
    has('暂无有效分享');
    await change(kid);
    has('暂无有效分享');
  });
}
