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
  testWidgets('按话题查经验', (t) async {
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
      await click('按话题查经验');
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

    Future<void> openCup() async {
      await see('保温杯甲');
      await click('保温杯甲');
      await see('型号 A1');
    }

    if (phase == 1) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await logout();
      }
      await enter(1);
      await see('婚礼花束');
      for (final pair in {
        '恋爱婚姻': '婚礼花束',
        '备孕孕期': '孕期日记',
        '育儿': '积木游戏',
        '家庭生活': '收纳盒',
        '运动健身': '晨跑',
        '成长教育': '阅读角',
        '父母养老': '陪伴散步',
        '人生故事': '故乡',
        '美食营养': '同龄家庭食谱',
      }.entries) {
        await click(pair.key);
        await see(pair.value);
      }
      await click('视频');
      await see('同龄家庭食谱');
      await t.enterText(find.byType(TextField).first, '同龄');
      await click('检索');
      await see('本人社区搜索');
      await click('同龄家庭食谱');
      await see('播放短片');
      expect(find.byType(Image), findsWidgets);
      final player = t.widget<VideoPlayer>(find.byType(VideoPlayer)).controller;
      await click('播放短片');
      await t.pump(const Duration(seconds: 2));
      expect(player.value.position, greaterThan(Duration.zero));
      await click('检索');
      await see('本人社区搜索');
      await tap(find.byTooltip('取消搜索'));
      await click('图文');
      await see('暂无可查看的经验');
      await click('好物');
      await see('A1 / 300ml');
      await see('B2 / 500ml');
      await openCup();
      await t.enterText(find.byKey(const ValueKey('question')), '杯盖好洗吗');
      await click('私密提问');
      await see('杯盖好洗吗');
      await change(0);
      await see('婚礼花束');
      expect(find.text('本人社区搜索'), findsNothing);
      await openCup();
      await see('杯盖好洗吗');
      await t.enterText(find.byType(TextField).at(1), '可以拆洗');
      await click('回复此问');
      await see('可以拆洗');
      await change(1);
      await see('本人社区搜索');
      await openCup();
      await see('可以拆洗');
      await back();
      await click('经验收藏与讨论');
      await see('本人社区搜索');
      await t.enterText(find.byType(TextField).first, '保温杯');
      await click('检索');
      await see('B2 / 500ml');
      await click('清除记录');
      await see('婚礼花束');
      expect(find.text('本人社区搜索'), findsNothing);
    } else {
      await click('我的');
      for (final entry in ['按话题查经验', '经验收藏与讨论']) {
        await click(entry);
        await see('婚礼花束');
        expect(find.text('本人社区搜索'), findsNothing);
        await back();
      }
      await logout();
    }
  });
}
