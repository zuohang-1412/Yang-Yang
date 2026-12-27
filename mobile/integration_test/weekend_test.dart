import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('一起安排周末，改期后双方核对', (t) async {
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

    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    const faults = bool.fromEnvironment('WORK_FAULTS');
    final transport = Transport();
    addTearDown(transport.close);
    Future<void> trigger(String action) async {
      expect(Uri.parse(Transport.origin).host, '127.0.0.1');
      await transport.send('POST', '/fixture/$fixture/$action');
    }

    app.main();
    await settle();
    final kid = fixture + 2;

    Future<void> open() async {
      await tap(find.text('时光').last);
      await tap(find.text('全部分类'));
      await tap(find.text('待办'));
      await tap(find.text('一起安排周末'));
    }

    Future<void> switchTo(int n) async {
      await back();
      await logout();
      await login(n);
      await trust(n);
      await open();
    }

    if (const bool.fromEnvironment('NOTES_OFFLINE')) {
      expect(find.text('重新连接'), findsOneWidget);
      expect(find.textContaining('图书馆'), findsNothing);
      return;
    }
    final id = const Uuid().v5(
      '6ba7b811-9dad-11d1-80b4-00c04fd430c8',
      'weekend-practice-$fixture',
    );
    final payload = jsonEncode({
      'title': '私人目标练字十次',
      'mine': 1797990000000,
      'peer': 0,
      'due_ms': 1797984000000,
      'past': '',
      'days': 30,
      'deleted_ms': 0,
    });
    Future<void> checkGoal({bool create = false}) async {
      final owner = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(owner, (api, t) async {
        if (create) {
          await api.writePrivateRecords(
            RecordChanges(
              items: [
                RecordUpdate(
                  kind: 'todos',
                  record: id,
                  version: 0,
                  payload: payload,
                ),
              ],
              importing: false,
            ),
            t,
          );
        }
        final row = await api.readPrivateRecord(
          RecordKey(kind: 'todos', record: id),
          t,
        );
        expect(row.payload, payload);
        expect(row.version, 1);
      });
    }

    const agreed = '去图书馆 · 已约好';
    if (const bool.fromEnvironment('READ_BACK')) {
      await open();
      expect(find.text(agreed), findsOneWidget);
      await checkGoal();
      await switchTo(fixture);
      expect(find.text('还没有共同待办'), findsOneWidget);
      expect(find.textContaining('图书馆'), findsNothing);
      await back();
      await logout();
      return;
    }
    if (!const bool.fromEnvironment('READ_BACK')) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      if (const bool.fromEnvironment('BIND_IN_APP')) {
        for (final adult in [fixture, fixture + 1]) {
          await login(adult);
          await tap(find.text('家人'));
          await tap(find.text('家庭管理'));
          await tap(find.text('孩子的档案'));
          await tap(find.text('绑定账号或沿用档案'));
          await tap(find.text('为原档案绑定本人账号'));
          if (adult == fixture) {
            await tap(find.textContaining('绑定本人手机号'));
            Future<void> fill(String key, String value) async {
              final f = find.byKey(ValueKey(key));
              await t.ensureVisible(f);
              await t.enterText(f, value);
            }

            await fill('档案昵称', '豆豆');
            await tap(find.text('核对原档案'));
            await fill('本人手机号', '1390000$kid');
            await fill('设置密码（至少 10 位）', 'fictional-test-$kid');
            await fill('再次输入密码', 'fictional-test-$kid');
            await tap(find.text('同意绑定并设置密码'));
          }
          await tap(find.textContaining('确认绑定 YY'));
          expect(
            find.text(adult == fixture ? '等待其他监护人复核' : '已绑定，沿用原档案'),
            findsOneWidget,
          );
          for (var i = 0; i < 3; i++) {
            await back();
          }
          await tap(find.text('首页'));
          await logout();
        }
      }
      await login(kid);
      await trust(kid);
      await checkGoal(create: true);

      await open();
      await tap(find.text('去图书馆'));
      await tap(find.textContaining('家人${fixture + 1} · YY'));
      final times = find.textContaining(
        RegExp(r'^20[0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:00$'),
      );
      final original = t.widget<Text>(times.first).data!;
      await tap(times.first);
      if (faults) await trigger('lost');
      await tap(find.text('确认邀请'));
      if (faults) await tap(find.text('按原请求重试'));
      expect(find.text('去图书馆 · 等待确认'), findsOneWidget);
      await switchTo(fixture + 1);
      expect(find.textContaining('练字'), findsNothing);
      await tap(find.text('接受邀请'));
      await switchTo(kid);
      expect(find.text(original), findsOneWidget);
      await tap(find.text('提议改期'));
      final changed = t.widget<Text>(times.first).data!;
      expect(original, isNot(changed));
      await tap(times.first);
      await tap(find.text('发送改期提议'));
      await switchTo(fixture + 1);
      expect(find.text(original), findsOneWidget);
      await tap(find.text('同意改期'));
      expect(find.text(changed), findsOneWidget);
      await switchTo(kid);
      expect(find.text(changed), findsOneWidget);
      expect(find.text(original), findsNothing);
      expect(find.text(agreed), findsOneWidget);
      if (faults) {
        await checkGoal();
        await trigger('delay');
        await t.tap(find.text('刷新共同待办'));
        await t.pump(const Duration(milliseconds: 150));
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump(const Duration(seconds: 3));
        expect(find.text(agreed), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await settle();
        expect(find.text(agreed), findsOneWidget);
      }
    }
  });
}
