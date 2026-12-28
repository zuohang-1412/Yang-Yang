import 'dart:convert';
import 'dart:io';

import 'package:video_player/video_player.dart';

import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';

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
  testWidgets('成长礼本人预览、暂缓冷启、拒收与撤回', (t) async {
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

    final picture = ui.PictureRecorder();
    final canvas = ui.Canvas(picture);
    canvas.drawColor(const Color(0xffbeddff), ui.BlendMode.src);
    canvas.drawCircle(
      const Offset(35, 32),
      21,
      Paint()..color = const Color(0xffffcf40),
    );
    canvas.drawRect(
      const Rect.fromLTWH(0, 80, 128, 48),
      Paint()..color = const Color(0xff62b768),
    );
    final drawing = await picture.endRecording().toImage(128, 128);
    final png = (await drawing.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    giftPicker = (kind) async => XFile.fromData(
      kind == '语音'
          ? base64Decode(
              'UklGRiQBAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQABAAAAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZXWFlaW1xdXl9gYWJjZGVmZ2hpamtsbW5vcHFyc3R1dnd4eXp7fH1+f4CBgoOEhYaHiImKi4yNjo+QkZKTlJWWl5iZmpucnZ6foKGio6SlpqeoqaqrrK2ur7CxsrO0tba3uLm6u7y9vr/AwcLDxMXGx8jJysvMzc7P0NHS09TV1tfY2drb3N3e3+Dh4uPk5ebn6Onq6+zt7u/w8fLz9PX29/j5+vv8/f7/',
            )
          : png,
    );
    addTearDown(() => giftPicker = null);
    const cold = bool.fromEnvironment('READ_BACK');
    Future<void> open() async {
      await tap(find.byTooltip('个人空间'));
      await tap(find.text('家人选礼'));
      await tap(find.text('我们的小家'));
    }

    Future<void> change(int n) async {
      await back();
      await back();
      await logout();
      await login(n);
      await trust(n);
      await open();
    }

    Future<void> send() async {
      await tap(find.text('预览回忆录'));
      await tap(find.text('确认选礼'));
      await tap(find.text('发送成长礼邀请'));
      expect(find.text('撤回邀请'), findsOneWidget);
    }

    final peer = find.textContaining('送给家人${fixture + 1} ·').last;
    if (!cold) {
      if (find.byTooltip('个人空间').evaluate().isNotEmpty) await logout();
      await trigger('seed');
      await login(fixture);
      await trust(fixture);
      await open();
      await tap(peer);
      await tap(find.text('家书'));
      await t.enterText(find.byType(TextField).last, '愿你自在成长');
      await tap(find.text('登记原作'));
      await tap(find.text('同意转交'));
      await tap(find.text('选入家书'));
      await tap(find.widgetWithText(ChoiceChip, '影像'));
      await tap(find.text('选择原创照片'));
      await tap(find.text('同意转交'));
      await tap(find.text('选入影像'));
      await tap(find.text('保存草稿'));
      expect(find.text('撤回邀请'), findsNothing);
      await send();
      await change(fixture + 1);
      await tap(find.text('预览成长礼'));
      expect(find.text('愿你自在成长'), findsOneWidget);
      final image = t.widget<Image>(find.byType(Image).last);
      expect((image.image as MemoryImage).bytes, png);
      expect(find.text('无法预览画面'), findsNothing);
      await tap(find.text('稍后决定'));
      expect(find.text('再看成长礼'), findsOneWidget);
      return;
    }
    await open();
    await transport.send('POST', '/extra/$fixture/delay');
    final button = find.text('再看成长礼');
    await t.ensureVisible(button);
    await settle();
    await t.tap(button);
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await back();
    await tap(find.text('家人选礼'));
    await t.pump(const Duration(seconds: 4));
    expect(find.text('愿你自在成长'), findsNothing);
    await tap(find.text('我们的小家'));
    await tap(find.text('再看成长礼'));
    expect(find.text('愿你自在成长'), findsOneWidget);
    await tap(find.text('拒绝接收'));
    expect(find.text('已拒收，不再提醒'), findsOneWidget);
    await change(fixture);
    await tap(peer);
    await tap(find.text('发送成长礼邀请'));
    await change(fixture + 1);
    expect(find.text('预览成长礼'), findsNothing);
    expect(find.text('再看成长礼'), findsNothing);
    await change(fixture);
    await tap(find.text('撤回邀请'));
    await tap(peer);
    await tap(find.text('选入影像'));
    await send();
    await transport.send('POST', '/extra/$fixture/family');
    await tap(find.byTooltip('刷新授权'));
    await tap(find.text('虚构第二家'));
    expect(find.text('撤回邀请'), findsNothing);
    await tap(find.text('我们的小家'));
    await tap(find.text('撤回邀请'));
    await change(fixture + 1);
    expect(find.text('预览成长礼'), findsNothing);
    await change(fixture);
    await tap(peer);
    await tap(find.text('预览回忆录'));
    expect(find.text('愿你自在成长'), findsOneWidget);

    await tap(find.text('选入家书'));
    await tap(find.widgetWithText(ChoiceChip, '语音'));
    await tap(find.text('选择原创 WAV'));
    await tap(find.text('同意转交'));
    await tap(find.text('选入语音'));
    await send();
    await change(fixture + 1);
    await tap(find.text('预览成长礼'));
    await tap(find.text('播放核对'));
    final controller =
        t
                .widget<ValueListenableBuilder<VideoPlayerValue>>(
                  find.byKey(const Key('gift-playback')),
                )
                .valueListenable
            as VideoPlayerController;
    final file = File.fromUri(Uri.parse(controller.dataSource));
    expect(await file.exists(), isTrue);
    await transport.send('POST', '/other/$fixture/withdraw');
    await t.pump(const Duration(seconds: 8));
    await settle();
    expect(find.text('播放核对'), findsNothing);
    expect(await file.exists(), isFalse);
    await change(fixture);
    await tap(peer);
    await tap(find.text('选入语音'));
    await tap(find.text('选入影像'));
    await send();
    await change(fixture + 1);
    await tap(find.text('预览成长礼'));
    expect(find.byType(Image), findsWidgets);
    await transport.send('POST', '/other/$fixture/revoke');
    await t.pump(const Duration(seconds: 8));
    await settle();
    expect(find.text('无法核实邀请，已关闭预览'), findsOneWidget);
    await tap(find.byTooltip('刷新授权'));
    expect(find.text('预览成长礼'), findsNothing);
  });
}
