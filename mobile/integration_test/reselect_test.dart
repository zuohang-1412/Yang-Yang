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
  testWidgets('独立管理后单项授权、代记、冷启与撤回', (t) async {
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

    Future<void> write(String name, String text, {bool reading = false}) async {
      await tap(find.byTooltip('新建'));
      await tap(find.text('日记'));
      if (reading) await tap(find.text('记为读书笔记'));
      for (final entry in {'entryTitle': name, 'entryBody': text}.entries) {
        final f = find.byKey(ValueKey(entry.key));
        await t.ensureVisible(f);
        expect(t.widget<TextField>(f).enableSuggestions, isFalse);
        await t.enterText(f, entry.value);
      }
      await tap(find.text('保存'));
      expect(find.text(name), findsWidgets);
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
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('作品分享'));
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
    Future<void> hub() async {
      await open();
      await tap(find.text('只分享一段近况').last);
    }

    Future<void> permissions() async {
      await tap(find.text('我的').last);
      await tap(find.text('我的档案'));
      await tap(find.text('核对家人仍能做的事'));
      await tap(find.text('核对 · 第二个家'));
      expect(find.textContaining('家长私人'), findsNothing);
    }

    Future<void> leave() async {
      await back();
      await back();
      await logout();
    }

    const line = '周末露营带帐篷';
    String? original;
    final parent = fixture + 1;
    final other = fixture + 3;
    Future<void> transfer(int who, String action) async {
      await login(who);
      await trust(who);
      if (who == kid) {
        original = await accountStorage.diaryOwner();
        expect(original, isNotEmpty);
        await write('露营日记', '私人吉他目标\n$line\n带水壶');
        await hub();
        await tap(find.text('从《露营日记》选一段'));
        await tap(find.text(line));
        await tap(find.textContaining(RegExp('第二个家.*家人${fixture + 1}')));
        await tap(find.text('预览对方视角'));
        await tap(find.text('确认发送'));
        await back();
        await back();
        await permissions();
        expect(find.textContaining(line), findsOneWidget);
        await back();
        await back();
      }
      await tap(find.text('我的').last);
      await tap(find.text('独立管理档案'));
      await tap(find.text('预览结束代管的影响'));
      await tap(find.text(action));
      await back();
      await logout();
    }

    final card = find.widgetWithText(Card, '单项协助 · 散步 · 家人$parent');
    Future<void> choose(String verb) async {
      await tap(find.descendant(of: card, matching: find.text(verb)));
      await tap(find.text('确认$verb'));
    }

    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await transfer(kid, '申请独立管理');
      await transfer(parent, '同意交接');
      await transfer(other, '同意交接');
      await login(kid);
      await trust(kid);
      await permissions();
      expect(await accountStorage.diaryOwner(), original);
      expect(find.textContaining(line), findsNothing);
      expect(find.byType(ChoiceChip), findsNWidgets(2));
      await tap(find.descendant(of: card, matching: find.text('选择这项帮助')));
      await tap(find.text('取消'));
      expect(find.text('协助中'), findsNothing);
      await choose('选择这项帮助');
      expect(find.text('协助中'), findsOneWidget);
      expect(find.textContaining(line), findsNothing);
      await tap(find.byWidgetPredicate((w) => w is ChoiceChip && !w.selected));
      expect(find.text('协助中'), findsNothing);
      await leave();
      await login(other);
      await trust(other);
      await tap(find.text('我的').last);
      await tap(find.text('我的档案'));
      await tap(find.text('核对家人仍能做的事'));
      expect(find.text('代记一次'), findsNothing);
      await leave();
      await login(parent);
      await trust(parent);
      await permissions();
      expect(find.textContaining('共读'), findsNothing);
      await tap(find.text('代记一次'));
      final confirm = find.text('确认代记一次');
      await t.ensureVisible(confirm);
      await settle();
      await t.tap(confirm);
      await t.tap(confirm, warnIfMissed: false);
      await settle();
      expect(find.textContaining('已代记 1 次'), findsOneWidget);
      return;
    }
    await permissions();
    expect(find.textContaining('已代记 1 次'), findsOneWidget);
    await leave();
    await login(kid);
    await trust(kid);
    await permissions();
    await choose('撤回协助');
    expect(find.text('协助中'), findsNothing);
    await choose('选择这项帮助');
    await leave();
    await login(parent);
    await trust(parent);
    await permissions();
    expect(find.textContaining('已代记 0 次'), findsOneWidget);
    await trigger('delay');
    await t.ensureVisible(find.text('重新核对'));
    await t.tap(find.text('重新核对'));
    await t.pump(const Duration(milliseconds: 250));
    IdentityRepository.receiptScope.value++;
    await Future<void>.delayed(const Duration(seconds: 4));
    await t.pump();
    expect(find.text('代记一次'), findsNothing);
    await trigger('expire');
    await tap(find.text('重新核对'));
    expect(find.text('核对 · 第二个家'), findsNothing);
    expect(find.text('代记一次'), findsNothing);
  });
}
