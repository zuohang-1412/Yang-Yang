import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('分龄首页与交接', (t) async {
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

    if (const bool.fromEnvironment('FAMILY')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      const parent = int.fromEnvironment('YY_PARENT');
      await login(parent);
      await trust(parent);
      await refresh();
      await tap(find.text('家人'));
      await tap(find.text('家庭管理'));
      await wait('一起共读并代记');
      await tap(find.text('一起共读并代记'));
      await wait('豆豆 · 代管中');
      await tap(find.text('亲子共读'));
      await tap(find.text('猜猜下一页'));
      await tap(find.text('共读结束'));
      await tap(find.text('保存这次共读'));
      await wait('已记录这次共读');
      await back();
      await back();
      await logout();
      await trigger('seed');
      await trigger('age14');
      await login(kid);
      await trust(kid);
      await refresh();
      await wait('青少年模式');
      await tap(find.text('青少年模式'));
      await wait('申请独立管理');
      await tap(find.text('申请独立管理'));
      await wait('等待全部');
      await back();
      await logout();
      for (final n in [fixture + 1, fixture + 3]) {
        await login(n);
        await tap(find.byTooltip('个人空间'));
        await tap(find.text('独立管理档案'));
        await wait('同意交接');
        await tap(find.text('同意交接'));
        await wait(n == fixture + 1 ? '已提交' : '交接完成');
        await back();
        await tap(find.text('退出此设备'));
        await tap(find.text('确认退出'));
      }
      await login(kid);
      await trust(kid);
      await refresh();
      await wait('已由本人独立管理');
      return;
    }
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      expect(find.text('成长模式'), findsNothing);
      await trust(kid);
      await refresh();
      await wait('成长模式');
      await tap(find.text('安排一次阅读'));
      await wait('书名');
      await back();
      await trigger('age13');
      await refresh();
      await wait('成长模式');
      await trigger('offline');
      await refresh();
      expect(find.text('成长模式'), findsNothing);
      await trigger('online');
      await trigger('late');
      await refresh();
      await trigger('online');
      await trigger('age14');
      await refresh();
      await wait('青少年模式');
      await t.pump(const Duration(seconds: 6));
      await wait('青少年模式');
      await trigger('age17');
      await refresh();
      await tap(find.text('青少年模式'));
      await wait('申请独立管理');
      await tap(find.text('申请独立管理'));
      await wait('等待全部');
      await back();
      await trigger('age18');
      await refresh();
      await wait('普通模式');
      return;
    }
    await wait('普通模式');
    await tap(find.text('普通模式'));
    await wait('核验并结束代管');
    final result = await transport.send('POST', '/fixture/$fixture/proof');
    await t.enterText(find.byType(TextField).first, result['proof'] as String);
    await tap(find.text('核验并结束代管'));
    await wait('交接完成');
    await back();
    await wait('已由本人独立管理');
    await trigger('untrust');
    await refresh();
    expect(find.text('普通模式'), findsNothing);
    await logout();
    await login(fixture + 1);
    expect(find.text('普通模式'), findsNothing);
  });
}
