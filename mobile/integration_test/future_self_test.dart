import 'package:yangyang/features/reminders.dart'
    show alerts, todoNotificationWarning;
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('未来信仅本人确认拆阅', (t) async {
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

    final cold = const bool.fromEnvironment('READ_BACK');
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
    }
    await refresh();

    const bell = '有信到期，前往个人时光';
    const body = '虚构星河来信';
    Future<void> enter() async {
      await wait('我的一天');
      await tap(find.text('我的一天'));
      await tap(find.text('写给未来的自己'));
    }

    Future<void> leave() async {
      await back();
      await back();
    }

    Future<List<LetterInfo>> list() => accountStorage.authenticated(
      (api, token) async => (await api.privateLetters(token)).items,
    );
    Future<void> write(String text) async {
      await wait('封存信件');
      await t.enterText(find.byKey(const Key('letter-body')), text);
      await tap(find.text('选择拆信日期'));
      await tap(find.text('确定'));
      await tap(find.text('封存信件'));
      await wait('封存');
      expect(find.text(text), findsNothing);
    }

    if (!cold) {
      await trigger('before');
      await enter();
      await write(body);
      await wait('第1封 · 封存');
      await write('虚构撤销');
      await wait('第2封 · 封存');
      await tap(find.text('改期').first);
      await tap(find.byIcon(Icons.chevron_right).last);
      await tap(find.text('1').last);
      await tap(find.text('确定'));
      await tap(find.text('确认改期'));
      expect((await list()).last.version, 2);
      await tap(find.text('撤销信件').first);
      await tap(find.text('确认撤销第2封并清除正文'));
      await wait('已撤回');
      expect(find.text('拆阅'), findsNothing);
      await trigger('after');
      return;
    }
    await enter();
    await wait('第1封 · 封存');
    await wait('已撤回');
    expect(find.text(body), findsNothing);
    await leave();
    await trigger('offline');
    await enter();
    await wait('重新核对信封');
    expect(find.textContaining('第1封'), findsNothing);
    await leave();
    await trigger('due');
    await trigger('online');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      alerts,
      (call) async =>
          call.method == 'notificationSettings' ? {'authorized': false} : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(alerts, null));
    expect(await todoNotificationWarning(), contains('允许秧秧通知'));
    await refresh();
    await tap(find.byTooltip('提醒与免打扰'));
    await wait(bell);
    expect(find.text(bell), findsOneWidget);
    expect(find.text(body), findsNothing);
    await back();
    final sealed = (await list()).first;
    expect(sealed.state, 'sealed');
    await logout();
    for (final adult in [fixture + 1, fixture + 3]) {
      await login(adult);
      await trust(adult);
      await refresh();
      expect(await list(), isEmpty);
      await tap(find.byTooltip('提醒与免打扰'));
      expect(find.text(bell), findsNothing);
      await back();
      await expectLater(
        accountStorage.authenticated(
          (api, token) => api.changePrivateLetter(
            LetterCommand(
              action: 'open',
              letter: sealed.letter,
              version: sealed.version,
              body: '',
              day: '',
              opensMs: 0,
            ),
            token,
          ),
        ),
        throwsA(
          isA<ApiFailure>().having((e) => e.code, 'code', 'record_missing'),
        ),
      );
      await tap(find.text('家人').last);
      await wait('家庭管理');
      if (adult == fixture + 1) {
        await wait('切换家庭');
        await tap(find.text('切换家庭'));
        final other = find
            .byType(ListTile)
            .evaluate()
            .where(
              (e) =>
                  e.widget is ListTile &&
                  (e.widget as ListTile).trailing == null &&
                  (e.widget as ListTile).subtitle is Column,
            )
            .single;
        final target = ((other.widget as ListTile).title as Text).data!;
        await tap(find.byWidget(other.widget));
        await wait(target);
        expect(find.textContaining('第1封'), findsNothing);
        expect(find.text(body), findsNothing);
      }
      expect(find.textContaining('第1封'), findsNothing);
      expect(find.text(body), findsNothing);
      await tap(find.text('时光').last);
      await tap(find.text('全部分类'));
      await tap(find.text('未来的信'));
      await wait('还没有信件');
      expect(find.textContaining('第1封'), findsNothing);
      expect(find.text(body), findsNothing);
      await logout();
    }
    await login(kid);
    await trust(kid);
    await refresh();
    expect((await list()).first.state, 'sealed');
    await enter();
    await wait('第1封 · 已到期');
    await tap(find.text('拆阅'));
    expect(find.text(body), findsNothing);
    await tap(find.text('取消'));
    expect((await list()).first.state, 'sealed');
    for (var i = 0; i < 2; i++) {
      await tap(find.text('拆阅'));
      expect(find.text(body), findsNothing);
      await tap(find.text('确认本人拆阅'));
      await wait('收起信纸');
      expect(find.text(body), findsOneWidget);
      await tap(find.text('收起信纸'));
      expect(find.text(body), findsNothing);
    }
    await trigger('after');
    for (final signal in [
      IdentityRepository.receiptScope,
      IdentityRepository.sessionRevision,
    ]) {
      await tap(find.text('拆阅'));
      await trigger('delay');
      await tap(find.text('确认本人拆阅'));
      await trigger('held');
      signal.value++;
      await settle();
      await t.pump(const Duration(seconds: 4));
      expect(find.textContaining('视角已变化'), findsOneWidget);
      expect(find.text(body), findsNothing);
      expect(find.textContaining('第1封'), findsNothing);
      await leave();
      if (signal == IdentityRepository.receiptScope) {
        await enter();
        await wait('第1封 · 已拆阅');
      }
    }
  });
}
