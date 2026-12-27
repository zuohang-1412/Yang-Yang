import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'dart:convert';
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
  testWidgets('近况仅一段，换号冷启和撤回', (t) async {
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

    Future<void> leave() async {
      await back();
      await back();
      await logout();
    }

    const line = '周末露营带帐篷';
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      await write('露营日记', '私人吉他目标\n$line\n带水壶\n私人未来信');
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, t) async {
        for (final s in (await api.privateRecordIndex(t)).items) {
          if (s.kind != 'diary' || s.deleted) continue;
          final row = await api.readPrivateRecord(
            RecordKey(kind: 'diary', record: s.record),
            t,
          );
          final data = jsonDecode(row.payload) as Map<String, dynamic>;
          if (data['title'] != '露营日记') continue;
          data['photo'] = 'private.jpg';
          data['audio'] = 'private.aac';
          await api.writePrivateRecords(
            RecordChanges(
              importing: false,
              items: [
                RecordUpdate(
                  kind: 'diary',
                  record: s.record,
                  version: row.version,
                  payload: jsonEncode(data),
                ),
              ],
            ),
            t,
          );
          return;
        }
        fail('缺少测试日记');
      });
      await hub();
      for (final cancel in [true, false]) {
        await tap(find.text('从《露营日记》选一段'));
        await tap(find.text(line));
        await tap(find.textContaining(RegExp('第二个家.*家人${fixture + 1}')));
        await tap(find.text('预览对方视角'));
        expect(find.text(line), findsOneWidget);
        expect(find.textContaining('私人'), findsNothing);
        if (cancel) {
          await tap(find.text('取消预览'));
          expect(find.text('撤回这段'), findsNothing);
        } else {
          await tap(find.text('确认发送'));

          expect(find.text('撤回这段'), findsOneWidget);
        }
      }
      await tap(find.text('从《露营日记》选一段'));
      await tap(find.text('带水壶'));
      await tap(find.textContaining(RegExp('第二个家.*家人${fixture + 1}')));
      await tap(find.text('预览对方视角'));
      await tap(find.text('确认发送'));
      await tap(find.text('复核分享范围'));
      expect(find.text(line), findsOneWidget);
      expect(find.text('带水壶'), findsOneWidget);
      expect(find.textContaining('仅此人可读'), findsNWidgets(2));
      expect(find.textContaining('家人${fixture + 1}'), findsNWidgets(2));
      await leave();
      await login(fixture + 3);
      await trust(fixture + 3);
      await hub();
      expect(find.text('暂时没有近况'), findsOneWidget);
      await leave();
      await login(fixture + 1);
      await trust(fixture + 1);
      await hub();
      await tap(find.text('家庭回顾'));
      await tap(find.textContaining('回顾 · 第二个家'));
      expect(find.text('带水壶'), findsOneWidget);
      await tap(find.text('切换回顾家庭'));
      await tap(find.textContaining(RegExp('^回顾 · (?!第二个家)')));
      expect(find.text('暂无可回顾的近况'), findsOneWidget);
      expect(find.text(line), findsNothing);
      await tap(find.text('切换回顾家庭'));
      await tap(find.textContaining('回顾 · 第二个家'));
      expect(find.text(line), findsOneWidget);
      expect(find.textContaining('私人'), findsNothing);
      return;
    }
    await hub();
    await trigger('delay');
    await t.tap(find.text('查看豆豆的近况').first);
    await t.pump(const Duration(milliseconds: 250));
    IdentityRepository.receiptScope.value++;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await Future<void>.delayed(const Duration(seconds: 4));
    await t.pump();
    expect(find.text(line), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(find.text('查看豆豆的近况'), findsNothing);
    await back();
    await back();
    await hub();
    await tap(find.text('家庭回顾'));
    await tap(find.textContaining('回顾 · 第二个家'));
    expect(find.text(line), findsOneWidget);
    await leave();
    await login(kid);
    await trust(kid);
    await hub();
    await tap(find.text('复核分享范围'));
    await tap(
      find.descendant(
        of: find.widgetWithText(ListTile, line),
        matching: find.text('撤回这段'),
      ),
    );
    expect(find.textContaining('无法追回'), findsOneWidget);
    await trigger('lost');
    await tap(find.text('确认撤回这段'));
    await tap(find.text('重试同一次撤回'));
    await tap(find.text('复核分享范围'));
    expect(find.textContaining('已失效'), findsOneWidget);
    expect(find.textContaining('仅此人可读'), findsOneWidget);
    await leave();
    await login(fixture + 1);
    await trust(fixture + 1);
    await hub();
    await tap(find.text('家庭回顾'));
    await tap(find.textContaining('回顾 · 第二个家'));
    await tap(find.text('刷新回顾'));
    expect(find.text('带水壶'), findsOneWidget);
    expect(find.text(line), findsNothing);
    expect(find.textContaining('私人'), findsNothing);
    // A separate local API session withdraws the remaining grant while the
    // recipient keeps the recap open. No device storage is shared.
    final api = ApiClient(transport);
    final password = 'fictional-test-$kid';
    final session = await api.login(
      PasswordLogin(
        password: password,
        phone: '1390000$kid',
        device: Platform.isIOS ? 'ios' : 'android',
      ),
    );
    try {
      final devices = await api.deviceBoard(session.token);
      if (!devices.here.trusted) {
        await api.approveDevice(
          DeviceApproval(
            password: password,
            recover: true,
            code: devices.here.code,
          ),
          session.token,
        );
      }
      final remaining = (await api.excerpts(session.token)).sent.single;
      expect(remaining.text, '带水壶');
      final key = ExcerptKey(ticket: remaining.ticket);
      await api.revokeExcerpt(key, session.token);
      await tap(find.text('刷新回顾'));
      expect(find.text('暂无可回顾的近况'), findsOneWidget);
      expect(find.text('带水壶'), findsNothing);
      await accountStorage.authenticatedOwner(
        (await accountStorage.diaryOwner())!,
        (client, token) async {
          await expectLater(
            client.openExcerpt(key, token),
            throwsA(
              isA<ApiFailure>().having((e) => e.code, 'code', 'unavailable'),
            ),
          );
        },
      );
    } finally {
      await api.signOut(session.token);
    }
    await leave();
  });
}
