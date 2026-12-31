import "package:yangyang/features/identity/presentation/sharing_page.dart";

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
  testWidgets('分享前检查', (t) async {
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
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      final target = chip.evaluate().isEmpty ? f : chip;
      await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
      await settle();
      await t.tap(target);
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
    for (
      var i = 0;
      i < 100 &&
          find.text('手机号登录').evaluate().isEmpty &&
          find.text('我的').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await settle();
    Future<void> click(String label) => tap(find.text(label));
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await settle();
    }

    Future<void> logout() async {
      await click('退出此设备');
      await click('确认退出');
    }

    Future<void> enter(int offset) async {
      await login(fixture + offset);
      await trust(fixture + offset);
      await click('我的');
      await click('分享前检查');
    }

    Future<void> see(String label) async {
      for (
        var i = 0;
        i < 140 && find.textContaining(label).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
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

    const note = '木勺手柄短，适合小锅';
    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(0);
      await t.enterText(find.byType(TextField).last, note);
      beforeSharingSave = () => throw StateError('injected');
      await click('保存受限文字稿');
      beforeSharingSave = null;
      await click('重试读取');
      await t.enterText(find.byType(TextField).last, note);
      await click('保存受限文字稿');
    } else {
      await click('我的');
      await click('分享前检查');
      await see(note);
    }
    final owner = (await accountStorage.diaryOwner())!;
    Future<List<RecordUpdate>> originals() =>
        accountStorage.authenticatedOwner(owner, (a, t) async {
          final index = await a.privateRecordIndex(t);
          return [
            for (final r in index.items)
              if (r.kind == 'diary' && !r.deleted)
                await a.readPrivateRecord(
                  RecordKey(kind: 'diary', record: r.record),
                  t,
                ),
          ];
        });
    final rows = await originals();
    expect(rows.length, 3);
    Future<void> choose(int i) async {
      await click('手选已同步素材');
      await see('日记 1');
      await click('日记 ${i + 1} · 第 ${rows[i].version} 版');
    }

    if (phase == 1) {
      await choose(rows.indexWhere((e) => e.payload.contains('journalPeople')));
      await see('多人授权不全');
      for (final video in [false, true]) {
        final i = rows.indexWhere(
          (e) =>
              !e.payload.contains('journalPeople') &&
              jsonDecode(e.payload).containsKey('video') == video,
        );
        await choose(i);
        await see('核对转交权限');
        await click('核对转交权限');
        await see('查看原片');
        await click('查看原片');
        await see('依次点选');
        final canvas = find.byKey(const Key('mask-canvas'));
        await Scrollable.ensureVisible(t.element(canvas), alignment: 0.5);
        await settle();
        final rect = t.getRect(canvas);
        await t.tapAt(rect.topLeft + const Offset(1, 1));
        await t.pump();
        await t.tapAt(rect.center);
        await see('已选 1/16');
        await click('生成遮挡预览');
        await see(video ? 'Share.mp4' : 'Share.png');
        expect(find.textContaining('虚构学校'), findsNothing);
        expect(find.textContaining('快递单'), findsNothing);
        expect(find.text('另存无声副本'), findsNothing);
        if (video) {
          await click('末帧');
          await see('第 10 / 10 帧');
          await click('回放无声副本');
          await see('再次回放');
        }
        await tap(find.textContaining('已核对权利'));
        await click('社区成员');
        await click('禁止转载');
        await click('本人确认范围');
        await see('已确认 · 社区成员');
        final src = rows[i];
        final now = (await originals()).singleWhere(
          (e) => e.record == src.record,
        );
        expect(now.payload == src.payload, isTrue);
        if (!video) {
          await click('取消处理');
          await see('已取消处理');
        } else {
          await accountStorage.authenticatedOwner(
            owner,
            (a, t) => a.writePrivateRecords(
              RecordChanges(
                items: [
                  RecordUpdate(
                    kind: 'diary',
                    record: src.record,
                    version: src.version,
                    payload: jsonEncode({
                      ...jsonDecode(src.payload) as Map,
                      'revoked': true,
                    }),
                  ),
                ],
                importing: false,
              ),
              t,
            ),
          );
          await see('已中断');
        }
        expect(find.textContaining('已确认 ·'), findsNothing);
        expect(find.textContaining('Share.'), findsNothing);
        await back();
      }
    } else {
      await choose(rows.indexWhere((e) => e.payload.contains('revoked')));
      await see('不可用');
      await back();
      await logout();
      await enter(1);
      expect(find.text(note), findsNothing);
      expect(find.text('手选已同步素材'), findsNothing);
      await back();
      await logout();
    }
  });
}
