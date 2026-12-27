import 'dart:convert';

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('孩子单选作品，换号核对两位家长和撤回', (t) async {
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

    const title = '蓝豆苗的秘密';
    const body = '我给它画了三颗星';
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
    const name = '读书笔记';
    const note = '小熊去旅行';
    if (const bool.fromEnvironment('NOTES_OFFLINE')) {
      expect(find.text('重新连接'), findsOneWidget);
      for (final text in [title, body, note, '星星']) {
        expect(find.textContaining(text), findsNothing);
      }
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
      await write(title, body);
      await write(name, note, reading: true);
      final childId = (await accountStorage.diaryOwner())!;
      await accountStorage.authenticatedOwner(childId, (api, t) async {
        expect((await api.preferencePolicy(t)).allowed, isFalse);
        expect((await api.chatEligibility(t)).eligible, isFalse);
      });
      await tap(find.text('我的').last);
      await tap(find.text('我的档案'));
      await tap(find.byTooltip('刷新作品'));
      expect(find.textContaining('登录后仍由家长协助'), findsOneWidget);
      expect(find.textContaining('主要代管'), findsOneWidget);
      expect(find.textContaining('共同代管'), findsOneWidget);
      await tap(find.text('家长协助范围').last);
      if (const bool.fromEnvironment('BIND_IN_APP')) {
        expect(find.text('身高 121.3 cm'), findsOneWidget);
        expect(find.textContaining('记录人 '), findsOneWidget);
      }
      expect(find.textContaining('小船靠岸了'), findsNothing);
      expect(find.textContaining('本人署名 · $childId'), findsNWidgets(2));
      expect(find.textContaining(body), findsOneWidget);
      expect(find.textContaining(note), findsOneWidget);
      await back();
      await write('另一篇感想', '小熊也想看星星', reading: true);
      await open();
      await tap(find.text(title));
      await tap(find.text('家人${fixture + 1}'));
      await tap(find.text('取消预览'));
      expect(find.text('撤回分享'), findsNothing);
      final owner = (await accountStorage.diaryOwner())!;
      final cancelled = await accountStorage.authenticatedOwner(
        owner,
        (api, t) => api.childWorks(t),
      );
      expect(cancelled.sent, isEmpty);
      if (faults) {
        await tap(find.text(name));
        await tap(find.text('家人${fixture + 1}'));
        await trigger('expire');
        await tap(find.text('确认分享这篇'));
        expect(find.textContaining('未能确认分享状态'), findsOneWidget);
        final denied = await accountStorage.authenticatedOwner(
          owner,
          (api, t) => api.childWorks(t),
        );
        expect(denied.sent, isEmpty);
        expect(denied.readers.single.nickname, '家人$fixture');
        await trigger('restore');
        await tap(find.byTooltip('刷新作品'));
      }
      await back();
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('我的摘记'));
      final query = find.byKey(const ValueKey('readingQuery'));
      for (final e in {
        '小熊': 2,
        '豆苗': 0,
        '三颗星': 0,
        '靠岸': 0,
        '家人': 0,
        '星星': 1,
        '读书笔记': 1,
        '旅行': 1,
      }.entries) {
        await t.enterText(query, e.key);
        await settle();
        expect(find.text('单篇预览'), findsNWidgets(e.value), reason: e.key);
        expect(find.textContaining(body), findsNothing);
      }
      await tap(find.text('单篇预览'));
      expect(find.textContaining('星星'), findsNothing);
      expect(find.text(note), findsOneWidget);
      await tap(find.text('家人${fixture + 1}'));
      await tap(find.text('家人$fixture'));
      expect(find.textContaining('仅给 家人$fixture'), findsOneWidget);
      if (faults) await trigger('lost');
      await tap(find.text('确认分享这篇'));
      if (faults) {
        await tap(find.text('重试刚才的确认'));
        final receipt = await accountStorage.authenticatedOwner(
          owner,
          (api, t) => api.childWorks(t),
        );
        expect(receipt.sent.single.revision, 1);
      }
      expect(find.text('撤回分享'), findsOneWidget);
      await back();
      await tap(find.text(name).first);
      expect(find.textContaining('已设置作品分享'), findsOneWidget);
      await back();
      return;
    }
    await tap(find.text('时光').last);
    await tap(find.byTooltip('更多时光选项'));
    await tap(find.text('我的摘记'));
    final search = find.byKey(const ValueKey('readingQuery'));
    await t.enterText(search, '小熊');
    await settle();
    expect(find.textContaining(note), findsOneWidget);
    expect(find.textContaining('星星'), findsOneWidget);
    expect(find.textContaining(body), findsNothing);
    expect(find.text('撤回分享'), findsOneWidget);
    final self = (await accountStorage.diaryOwner())!;
    // Simulate a concurrent editor through the authenticated record API.
    Future<void> modify(bool trash) =>
        accountStorage.authenticatedOwner(self, (api, token) async {
          for (final stamp in (await api.privateRecordIndex(token)).items) {
            if (stamp.kind != 'diary' || stamp.deleted) continue;
            final row = await api.readPrivateRecord(
              RecordKey(kind: 'diary', record: stamp.record),
              token,
            );
            final fields = jsonDecode(row.payload) as Map<String, dynamic>;
            if (fields['title'] != '另一篇感想') continue;
            if (trash) {
              fields['trashedAt'] = DateTime.now().toIso8601String();
            } else {
              fields['body'] = '小熊看见了月亮';
            }
            await api.writePrivateRecords(
              RecordChanges(
                importing: false,
                items: [
                  RecordUpdate(
                    kind: 'diary',
                    record: row.record,
                    version: row.version,
                    payload: jsonEncode(fields),
                  ),
                ],
              ),
              token,
            );
            return;
          }
          fail('缺少另一篇笔记');
        });
    await modify(false);
    await tap(find.text('单篇预览'));
    expect(find.text('确认分享这篇'), findsNothing);
    expect(find.textContaining('星星'), findsNothing);
    await tap(find.byTooltip('刷新作品'));
    expect(find.textContaining('月亮'), findsOneWidget);
    await tap(find.text('单篇预览'));
    expect(find.text('小熊看见了月亮'), findsOneWidget);
    await tap(find.text('取消预览'));
    await modify(true);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(find.textContaining('月亮'), findsNothing);
    expect(find.textContaining(note), findsOneWidget);
    await back();
    await logout();
    var withdrawn = false;
    for (final n in [fixture + 1, fixture, kid, fixture]) {
      await login(n);
      await trust(n);
      await open();
      if (n == kid) {
        await tap(find.text('撤回分享'));
        expect(find.text('已撤回'), findsOneWidget);
      } else {
        if (n != fixture || withdrawn) {
          expect(find.text('还没有收到作品'), findsOneWidget);
        }
        expect(find.textContaining('星星'), findsNothing);
        expect(find.text(title), findsNothing);
        expect(find.textContaining(body), findsNothing);
        expect(
          find.text(name),
          n == fixture && !withdrawn ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('豆豆 · $note'),
          n == fixture && !withdrawn ? findsOneWidget : findsNothing,
        );
        if (n == fixture && !withdrawn && faults) {
          await trigger('delay');
          await t.tap(find.byTooltip('刷新作品'));
          await t.pump(const Duration(milliseconds: 250));
          expect(find.byType(LinearProgressIndicator), findsWidgets);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await t.pump();
          await Future<void>.delayed(const Duration(milliseconds: 2300));
          await t.pump();
          expect(find.textContaining(note), findsNothing);
          t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await settle();
          expect(find.text('豆豆 · $note'), findsOneWidget);
        }
        if (n == fixture) withdrawn = true;
      }
      await back();
      if (n == kid) await write('撤回之后', '我还可以继续写');
      await logout();
    }
  });
}
