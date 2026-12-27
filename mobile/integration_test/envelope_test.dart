import 'package:yangyang/api/client.g.dart';

import 'dart:convert';

import 'package:video_player/video_player.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/envelope.dart';
import 'package:file_selector/file_selector.dart';

import 'backup_sample.dart';

import 'package:yangyang/features/reminders.dart' show vault;

import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/account_storage.dart';

import 'package:yangyang/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('未来信封，换号冷启和撤回', (t) async {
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

    Future<void> open() async {
      await tap(find.text('时光').last);
      await tap(find.byTooltip('更多时光选项'));
      await tap(find.text('作品分享'));
    }

    final transport = Transport();
    addTearDown(transport.close);
    Future<void> trigger(String action) async {
      expect(Uri.parse(Transport.origin).host, '127.0.0.1');
      await transport.send('POST', '/fixture/$fixture/$action');
    }

    const cold = bool.fromEnvironment('READ_BACK');
    envelopeClock = () => DateTime(2031, 1, cold ? 2 : 1);
    app.main();
    await settle();
    final kid = fixture + 2;

    Future<void> hub() async {
      await open();
      await tap(find.text('未来信封'));
    }

    final files = {
      'wav': base64Decode(
        'UklGRiQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQABAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXp7fH1+f4CBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr/AwcLDxMXGx8jJysvMzc7P0NHS09TV1tfY2drb3N3e3+Dh4uPk5ebn6Onq6+zt7u/w8fLz9PX29/j5+vv8/f7/',
      ),
      'mp4': sampleVideo(),
    };
    envelopePicker = (ext) async =>
        XFile.fromData(files[ext]!, name: 'sample.$ext');

    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(kid);
      await trust(kid);
      await hub();
      for (final type in ['文字', '语音', '视频']) {
        await tap(find.widgetWithText(ChoiceChip, type));
        await t.enterText(find.byType(TextField).first, '2031-01-02');
        if (type == '文字') {
          await t.enterText(find.byType(TextField).last, '春天的约定');
        }
        await tap(
          type == '文字' ? find.text('保存草稿') : find.textContaining('选择并保存'),
        );
        expect(find.text('$type · 2031-01-02 · 草稿'), findsOneWidget);
      }
      return;
    }
    const bell = '有信封到期，请本人核对';
    await tap(find.byTooltip('提醒与免打扰'));
    for (var n = 0; n < 30 && find.text(bell).evaluate().isEmpty; n++) {
      await settle();
    }
    expect(find.text('春天的约定'), findsNothing);
    await tap(find.text(bell));
    expect(find.textContaining('· 到期'), findsNWidgets(3));
    final owner = await accountStorage.diaryOwner();
    Future<List> data() async =>
        jsonDecode((await vault.read(key: 'envelopes.v1.$owner'))!);
    final rows = await data();
    expect(base64Decode(rows[1][1]), files['wav']);
    expect(base64Decode(rows[2][1]), files['mp4']);
    await t.enterText(find.byType(TextField).first, '2031-01-03');
    await tap(find.text('改期').first);
    envelopeClock = () => DateTime(2031, 1, 2);
    await tap(find.byTooltip('刷新信封'));
    expect(find.textContaining('有信到期'), findsOneWidget);
    expect(find.textContaining('· 到期'), findsNWidgets(2));
    envelopeClock = () => DateTime(2031, 1, 3);
    await tap(find.byTooltip('刷新信封'));
    for (final i in [1, 2]) {
      await tap(find.text('核对内容与收信人').at(i));
      for (var n = 0; n < 20 && find.text('播放核对').evaluate().isEmpty; n++) {
        await settle();
      }
      final controller =
          t
                  .widget<ValueListenableBuilder<VideoPlayerValue>>(
                    find.byKey(const Key('envelope-playback')),
                  )
                  .valueListenable
              as VideoPlayerController;
      await tap(find.text('播放核对'));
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
        controller.value.isCompleted ||
            controller.value.position > Duration.zero,
        isTrue,
      );
      debugPrint(
        '媒体 $i 已核验 ${controller.value.position} / ${controller.value.duration} 完成 ${controller.value.isCompleted}',
      );
      await tap(find.text('对方拒收，停止核对'));
    }
    for (final reason in ['已换号', '关系变化', '对方拒收']) {
      await tap(find.text('核对内容与收信人').first);
      expect(find.text('春天的约定'), findsOneWidget);
      await tap(find.text('$reason，停止核对'));
      expect((await data())[0][3], isEmpty);
    }
    await tap(find.text('核对内容与收信人').first);
    await tap(find.textContaining('确认 · ').first);
    expect((await data())[0][3], isNotEmpty);
    await tap(find.text('核对内容与收信人').first);
    final stale = t
        .widget<OutlinedButton>(
          find
              .widgetWithText(
                OutlinedButton,
                (t.widget<Text>(find.textContaining('已核对 · ').first)).data!,
              )
              .first,
        )
        .onPressed!;
    await trigger('expire');
    await tap(find.textContaining('已核对 · ').first);
    expect(find.textContaining('收信人已变化'), findsOneWidget);
    await tap(find.text('撤回并清除内容').first);
    stale();
    await settle();
    expect((await data())[0][1], isEmpty);
    expect((await data())[0][3], isEmpty);
    expect(find.textContaining('已撤回'), findsOneWidget);
    expect(find.textContaining('已交付'), findsNothing);
    expect(find.textContaining('已读'), findsNothing);
    await t.enterText(find.byType(TextField).first, '2031-01-04');
    await tap(find.text('改期').first);
    await tap(find.text('撤回并清除内容').last);
    await t.binding.handlePopRoute();
    await settle();
    expect(find.text(bell), findsNothing);
    envelopeClock = () => DateTime(2031, 1, 4);
    envelopeChanges.value++;
    for (var n = 0; n < 30 && find.text(bell).evaluate().isEmpty; n++) {
      await settle();
    }
    expect(find.text(bell), findsOneWidget);
    IdentityRepository.receiptScope.value++;
    await settle();
    expect(find.text(bell), findsNothing);
    await tap(find.byTooltip('返回首页'));
    await logout();
    await login(fixture + 1);
    await trust(fixture + 1);
    expect(await accountStorage.diaryOwner(), isNot(owner));
    await tap(find.byTooltip('提醒与免打扰'));
    await settle();
    expect(find.text(bell), findsNothing);
    expect(find.text('春天的约定'), findsNothing);
    expect((await data())[1][1], isNotEmpty);
  });
}
