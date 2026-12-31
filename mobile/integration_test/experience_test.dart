import 'package:file_selector/file_selector.dart';
import 'package:video_player/video_player.dart';
import "package:yangyang/features/identity/presentation/experience.dart";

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
  testWidgets('经验收藏与讨论', (t) async {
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
      await click('经验收藏与讨论');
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

    Future<void> change(int n) async {
      await back();
      await logout();
      await enter(n);
    }

    Future<void> choose(String title) async {
      await see(title);
      await tap(find.textContaining(title).first);
      await see('私密问答');
    }

    Future<void> write(String text, String action) async {
      await t.enterText(
        find.byKey(ValueKey(action == '私密提问' ? 'question' : 'practice')),
        text,
      );
      await click(action);
      await see(text);
    }

    Future<void> govern(String kind, String action, String reason) async {
      await back();
      await click('公开经验治理');
      await click('$kind $kind');
      await click(action);
      await click('确认 · $reason');
      await back();
      await click('经验收藏与讨论');
    }

    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(1);
      await t.enterText(find.byType(TextField).first, '阅读');
      await click('检索');
      expect(find.textContaining('烘蛋'), findsNothing);
      await choose('其他读者想法');
      await see('《海岛》第三章');
      await write('灯塔是谁的约定', '私密提问');
      await click('收藏');
      await t.enterText(find.byType(TextField).first, '餐桌');
      for (final title in ['配色设计', '周末菜单', '灵感笔记']) {
        await click('检索');
        await choose(title);
        expect(find.byType(Image), findsWidgets);
        if (title == '灵感笔记') {
          await see('播放短片');
          for (var play = 0; play < 2; play++) {
            final p = t
                .widget<VideoPlayer>(find.byType(VideoPlayer))
                .controller;
            await click('播放短片');
            await t.pump(const Duration(seconds: 2));
            expect(p.value.hasError, isFalse);
            expect(p.value.position, greaterThan(Duration.zero));
          }
        }
        await click('收藏');
        afterExperienceWrite = (a) {
          if (a == '取消') throw StateError('丢回执');
        };
        await click('取消收藏');
        afterExperienceWrite = null;
        await click('重试');
        await click('收藏');
        await see('取消收藏');
      }
      await click('检索');
      await choose('小火加盖');
      final data =
          (t.widget<Image>(find.byType(Image).first).image as MemoryImage)
              .bytes;
      practicePicker = () async =>
          XFile.fromData(base64Decode(base64Encode(data)));
      await click('添加成品照片');
      practicePicker = null;
      await see('移除照片');
      await write('实践后加盖更嫩', '已实践，保存追评');
      expect(find.byType(Image), findsAtLeastNWidgets(2));
      await click('收藏');
    } else {
      await click('我的');
      await click('经验收藏与讨论');
      await click('我的收藏');
      await choose('小火加盖');
      await see('实践后加盖更嫩');
      await change(3);
      await choose('其他读者想法');
      expect(find.text('灯塔是谁的约定'), findsNothing);
      await write('小舟在等谁', '私密提问');
      await change(0);
      await choose('其他读者想法');
      await see('小舟在等谁');
      await t.enterText(find.byType(TextField).at(1), '是船长的约定');
      await tap(find.text('回复此问').first);
      await see('是船长的约定');
      await change(3);
      await choose('其他读者想法');
      expect(find.text('是船长的约定'), findsNothing);
      await change(2);
      await choose('其他读者想法');
      expect(find.text('灯塔是谁的约定'), findsNothing);
      expect(find.text('小舟在等谁'), findsNothing);
      await govern('灵感', '下架', '违反社区规则');
      await change(0);
      await govern('菜单', '撤回', '本人申请');
      await change(1);
      await click('我的收藏');
      await see('已失效 · 2 条');
      await choose('其他读者想法');
      await see('是船长的约定');
      expect(find.text('小舟在等谁'), findsNothing);
      await govern('设计', '屏蔽', '个人偏好');
      await click('我的收藏');
      await see('已失效 · 5 条');
      expect(find.textContaining('晚风'), findsNothing);
      await back();
      await logout();
    }
  });
}
