import 'dart:io';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:video_player/video_player.dart';
import 'package:yangyang/features/family_gift.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本机选礼与转交授权', (t) async {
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
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      if (chip.evaluate().length == 1) f = chip;
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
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
    final files = {
      'wav': base64Decode(
        'UklGRiQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQABAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXp7fH1+f4CBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr/AwcLDxMXGx8jJysvMzc7P0NHS09TV1tfY2drb3N3e3+Dh4uPk5ebn6Onq6+zt7u/w8fLz9PX29/j5+vv8/f7/',
      ),
      'png': base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    };
    giftPicker = (kind) async =>
        XFile.fromData(files[kind == '语音' ? 'wav' : 'png']!);
    addTearDown(() => giftPicker = null);
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(fixture);
      await trust(fixture);
    }
    Future<void> open() async {
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('家人选礼'));
      await tap(find.byType(ChoiceChip).first);
    }

    Future<void> close() async {
      await back();
      await back();
    }

    await open();
    await tap(find.textContaining('送给豆豆'));
    if (!cold) {
      await tap(find.text('毕业'));
      for (final kind in kinds) {
        await tap(find.widgetWithText(ChoiceChip, kind));
        if (kind == '身高体重变化') await tap(find.textContaining('被记录人 豆豆'));
        if (kind == '影像' || kind == '语音') {
          await tap(find.text(kind == '影像' ? '选择原创照片' : '选择原创 WAV'));
        } else {
          await t.enterText(
            find.byType(TextField).last,
            kind == '家书'
                ? '愿你自在成长'
                : kind == '成长里程碑'
                ? '第一次骑车'
                : '120/24 → 127/26',
          );
          await tap(find.text('登记原作'));
        }
        await tap(find.text(kind == '身高体重变化' ? '单独同意健康资料转交' : '同意转交'));
        await tap(find.text('选入$kind'));
      }
      await tap(find.text('保存草稿'));
      expect(find.text('已存本机草稿'), findsOneWidget);
    } else {
      expect(find.text('已恢复本机草稿'), findsOneWidget);
    }
    await tap(find.text('预览回忆录'));
    expect(find.text('毕业 · 给豆豆'), findsOneWidget);
    expect(find.text('愿你自在成长'), findsOneWidget);
    expect(find.text('第一次骑车'), findsOneWidget);
    expect(find.text('120/24 → 127/26'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    expect(find.text('确认选礼'), findsNothing);
    await tap(find.text('播放核对'));
    final controller =
        t
                .widget<ValueListenableBuilder<VideoPlayerValue>>(
                  find.byKey(const Key('gift-playback')),
                )
                .valueListenable
            as VideoPlayerController;
    for (
      var n = 0;
      n < 40 &&
          !controller.value.isCompleted &&
          controller.value.position == Duration.zero;
      n++
    ) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(controller.value.hasError, isFalse);
    expect(controller.value.duration, greaterThan(Duration.zero));
    expect(
      controller.value.isCompleted || controller.value.position > Duration.zero,
      isTrue,
    );
    debugPrint(
      '语音 ${controller.value.position} / ${controller.value.duration}',
    );
    if (!cold) return;
    final peer = '家人${fixture + 1}';
    final temporary = File.fromUri(Uri.parse(controller.dataSource));
    expect(await temporary.exists(), isTrue);
    await tap(find.textContaining('送给$peer'));
    expect(find.text('愿你自在成长'), findsNothing);
    expect(await temporary.exists(), isFalse);
    await tap(find.text('家书'));
    await t.enterText(find.byType(TextField).last, '共同创作的信');
    await tap(find.textContaining('涉及$peer'));
    await tap(find.text('登记原作'));
    await tap(find.text('同意转交'));
    expect(find.text('选入家书'), findsNothing);
    await close();
    await logout();
    await login(fixture + 1);
    await trust(fixture + 1);
    await open();
    expect(find.text('愿你自在成长'), findsNothing);
    await tap(find.text('同意转交'));
    await close();
    await logout();
    await login(fixture);
    await trust(fixture);
    await open();
    await tap(find.textContaining('送给$peer'));
    await tap(find.text('选入家书'));
    await tap(find.text('预览回忆录'));
    expect(find.text('共同创作的信'), findsOneWidget);
    await tap(find.text('确认选礼'));
    expect(find.text('已确认选礼，尚未发送'), findsOneWidget);
    await back();
    await tap(find.text('家人选礼'));
    await tap(find.byType(ChoiceChip).first);
    await tap(find.textContaining('送给$peer'));
    expect(find.text('已确认选礼，尚未发送'), findsOneWidget);
    await tap(find.text('请助手整理草稿'));
    await trigger('lost');
    await tap(find.text('发送成长礼邀请'));
    expect(find.text('共同创作的信'), findsNothing);
    expect(find.textContaining('授权已变化'), findsOneWidget);
    await transport.send('POST', '/extra/$fixture/family');
    await tap(find.byTooltip('刷新授权'));
    await tap(find.textContaining('送给豆豆'));
    await tap(find.text('预览回忆录'));
    expect(find.text('愿你自在成长'), findsOneWidget);
    await tap(find.text('虚构第二家'));
    expect(find.text('愿你自在成长'), findsNothing);
    expect(find.textContaining('送给豆豆'), findsNothing);
    await tap(find.text('我们的小家'));
    await tap(find.textContaining('送给豆豆'));
    await transport.send('POST', '/extra/$fixture/delay');
    final preview = find.text('预览回忆录');
    await t.ensureVisible(preview);
    await settle();
    await t.tap(preview);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await back();
    await tap(find.text('家人选礼'));
    await tap(find.text('虚构第二家'));
    await t.pump(const Duration(seconds: 4));
    expect(find.text('愿你自在成长'), findsNothing);
    expect(find.textContaining('送给豆豆'), findsNothing);
  });
}
