import 'dart:io';

import 'package:video_player/video_player.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('互动与个性化推荐', (t) async {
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
      await click('互动与个性化推荐');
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

    void first(String title) {
      expect(
        t
            .widgetList<ListTile>(find.byType(ListTile))
            .map((w) => w.title)
            .whereType<Text>()
            .first
            .data,
        title,
      );
    }

    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(1);
      await see('婚礼花束');
      first('婚礼花束');
      await click('保温杯甲');
      await see('点赞');
      await click('点赞');
      await see('取消点赞');
      await click('关注');
      await see('取消关注');
      await click('收藏');
      await see('取消收藏');
      await t.enterText(find.byType(TextField).at(1), '杯口圆滑');
      await click('提交评论');
      await see('社区评论 · 杯口圆滑');
      await click('查看推荐');
      await see('开启个性化');
      first('婚礼花束');
      await click('开启个性化');
      await see('关闭个性化');
      first('保温杯甲');
      await click('保温杯甲');
      await see('减少同类');
      await click('减少同类');
      await see('婚礼花束');
      first('婚礼花束');
      await click('关闭个性化');
      await see('开启个性化');
      first('婚礼花束');
      await click('拒绝统计');
      await see('同意统计');
      await click('查看推荐');
      await see('未开启 · 0 次');
      await click('同意统计');
      await see('已同意 · 0 次');
      await click('查看推荐');
      await see('已同意 · 1 次');
      await t.enterText(find.byType(TextField).first, '保温杯');
      await click('检索');
      await see('本人社区搜索');
      await click('清除记录');
      await see('婚礼花束');
      await see('已同意 · 1 次');
      final leftover = await Directory.systemTemp.createTemp('yy-experience-');
      await File('${leftover.path}/preview.mp4').writeAsString('fixture');
    } else {
      await click('我的');
      await click('互动与个性化推荐');
      await see('已同意 · 2 次');
      expect(
        Directory.systemTemp.listSync().where(
          (d) => d.path.contains('/yy-experience-'),
        ),
        isEmpty,
      );
      expect(find.text('本人社区搜索'), findsNothing);
      await click('撤回统计');
      await see('未开启 · 0 次');
      await click('查看推荐');
      await see('未开启 · 0 次');
      await change(3);
      await see('未开启 · 0 次');
      await click('保温杯甲');
      await see('社区评论 · 杯口圆滑');
      expect(find.text('取消关注'), findsNothing);
      await back();
      await click('经验收藏与讨论');
      await see('同龄家庭食谱');
      Future<void> invalidate(String title, bool block) async {
        await click(title);
        await see('播放短片');
        final provider = t
            .widgetList<Image>(find.byType(Image))
            .map((i) => i.image)
            .whereType<MemoryImage>()
            .first;
        final cache = PaintingBinding.instance.imageCache;
        expect(cache.statusForKey(provider).untracked, isFalse);
        final player = t
            .widget<VideoPlayer>(find.byType(VideoPlayer))
            .controller;
        final file = File.fromUri(Uri.parse(player.dataSource));
        expect(file.existsSync(), isTrue);
        if (block) {
          await click('屏蔽作者');
          await see('暂无可查看的经验');
        } else {
          final api = ApiClient(Transport());
          final user = await api.login(
            PasswordLogin(
              password: 'fictional-test-$fixture',
              phone: '1390000$fixture',
              device: 'ios',
            ),
          );
          await api.moderateExperience(
            const ModerationRequest(
              item: 'P5',
              action: '撤回',
              reason: '本人申请',
              version: 0,
            ),
            user.token,
          );
          api.transport.close();
          await see('暂不可用');
        }
        await settle();
        expect(cache.statusForKey(provider).untracked, isTrue);
        expect(find.byType(VideoPlayer), findsNothing);
        expect(file.existsSync(), isFalse);
      }

      await invalidate('同龄家庭食谱', false);
      await back();
      await click('互动与个性化推荐');
      await see('婚礼花束');
      expect(find.text('同龄家庭食谱'), findsNothing);
      await invalidate('灵感笔记 · 观察短片里的色彩', true);
      await click('查看推荐');
      await see('暂无可查看的经验');
      await back();
      await logout();
    }
  });
}
