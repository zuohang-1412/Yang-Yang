import 'package:yangyang/features/scene_store.dart';

import 'dart:convert';

import 'package:flutter/services.dart';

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
  testWidgets('跟读与情景对话', (t) async {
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
      await t.tap(f.hitTestable());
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
    await settle();
    Future<void> click(String label) => tap(find.text(label));
    Future<void> inject(String action) async {
      final http = HttpClient();
      try {
        final req = await http.postUrl(
          Uri.parse('${Transport.origin}/fixture/$action'),
        );
        final res = await req.close();
        expect(res.statusCode, 200);
        await res.drain<void>();
      } finally {
        http.close(force: true);
      }
    }

    Future<void> logout() async {
      await t.binding.handlePopRoute();
      await settle();
      await click('我的');
      await click('退出此设备');
      await click('确认退出');
    }

    Future<void> open(int n) async {
      await login(n);
      await trust(n);
      await click('语言进度');
    }

    for (
      int i = 0;
      i < 60 &&
          find.text('手机号登录').evaluate().isEmpty &&
          find.text('我的').evaluate().isEmpty;
      i++
    ) {
      await t.pump(const Duration(milliseconds: 200));
    }
    if (phase == 1 || phase == 3) {
      if (find.text('手机号登录').evaluate().isEmpty) {
        await click('我的');
        await click('退出此设备');
        await click('确认退出');
      }
      await open(fixture);
    } else {
      await click('语言进度');
    }
    if (phase == 3) {
      // Only for an isolated, silent Android emulator. Never enable on hardware.
      expect(
        Platform.isAndroid && const bool.fromEnvironment('YY_SILENT_AVD'),
        isTrue,
      );
      await click('豆豆');
      await click('跟读与情景对话');
      await settle();
      await click('开始录音');
      expect(find.text('结束录音'), findsOneWidget);
      await t.pump(const Duration(seconds: 2));
      await click('结束录音');
      expect(find.text('保留录音和进度'), findsNothing);
      await click('回放本次');
      await t.pump(const Duration(seconds: 5));
      await settle();
      await click('保留录音和进度');
      final owner = (await accountStorage.diaryOwner())!;
      final board = await accountStorage.authenticatedOwner(
        owner,
        (api, t) => api.languageProgress(t),
      );
      final s = SceneStore(
        (await sceneRoot)!,
        owner,
        board.children.singleWhere((c) => c.nickname == '豆豆').authorization,
      );
      final entry = (await s.history()).single;
      expect(await s.audio(entry.id).length(), greaterThan(128));
      await click('删除录音，保留进度');
      expect(await s.audio(entry.id).exists(), false);
      expect((await s.history()).single.recorded, false);
      return;
    }
    var permission = false, fail = false, allowRequest = false;
    expect(
      base64Decode(const String.fromEnvironment('YY_PULSE')).length,
      greaterThan(100),
    );
    String? path;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async {
        switch (call.method) {
          case 'create':
            messenger.setMockMethodCallHandler(
              MethodChannel(
                'com.llfbandit.record/events/${call.arguments['recorderId']}',
              ),
              (c) async => null,
            );
          case 'hasPermission':
            if (call.arguments['request'] == true && allowRequest) {
              permission = true;
            }
            return permission;
          case 'start':
            path = call.arguments['path'];
            if (fail) throw PlatformException(code: 'write');
            final signal = base64Decode(
              const String.fromEnvironment('YY_PULSE'),
            );

            File(path!).writeAsBytesSync(signal, flush: true);
            return null;
          case 'stop':
            return path;
        }
        return null;
      },
    );
    Future<void> background() async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await settle();
    }

    Future<void> practice(String kid) async {
      await click(kid);
      await click('跟读与情景对话');
      await settle();
      expect(find.text('开始录音'), findsOneWidget);
    }

    await practice('豆豆');
    if (phase == 1) {
      await click('开始录音');
      expect(find.textContaining('未允许'), findsOneWidget);
      await click('只记进度');
      expect(find.text('仅进度'), findsOneWidget);
      allowRequest = true;
      await click('开始录音');
      expect(find.textContaining('已允许'), findsOneWidget);
      expect(path, isNull);
      for (final cue in ['古诗词', '1 级', '2 级']) {
        await tap(find.textContaining(cue).first);
        await click('开始录音');
        await click('取消本次');
        expect(await File(path!).exists(), false);
        fail = true;
        await click('开始录音');
        expect(find.textContaining('操作失败'), findsOneWidget);
        fail = false;
        await click('开始录音');
        expect(find.text('结束录音'), findsOneWidget);
        expect(await File(path!).length(), greaterThan(100));
        if (cue == '古诗词') {
          await t.pump(const Duration(seconds: 31));
          await settle();
          expect(find.text('结束录音'), findsNothing);
        } else {
          await click('结束录音');
        }
        await click('回放本次');
        expect(find.text('停止回放'), findsOneWidget);
        await click('只记进度');
        expect(await File(path!).exists(), false);
      }
      for (final mode in ['问答', '孩子原话', '配音']) {
        await click(mode);
        await click('开始录音');
        await click('结束录音');
        if (mode == '配音') {
          expect(find.text('保留录音和进度'), findsNothing);
          await click('回放本次');
          await t.pump(const Duration(seconds: 4));
          await settle();
        }
        await click(mode == '配音' ? '保留录音和进度' : '取消本次');
      }
      expect(find.text('回放'), findsOneWidget);
      await click('开始录音');
      await click('跟读与情景对话');
      await settle();
      expect(await File(path!).exists(), false);
      await practice('芽芽');
      expect(find.text('回放'), findsNothing);
      await click('开始录音');
      expect(find.text('结束录音'), findsOneWidget);
      await background();
      expect(await File(path!).exists(), false);
      return;
    }
    await click('回放');
    expect(find.text('停止回放'), findsOneWidget);
    await background();
    expect(find.text('停止回放'), findsNothing);
    await practice('豆豆');
    expect(find.text('回放'), findsOneWidget);
    await click('删除录音，保留进度');
    expect(find.text('仅进度'), findsNWidgets(5));
    await logout();
    await open(fixture + 1);
    await practice('豆豆');
    expect(find.text('仅进度'), findsNothing);
    permission = true;
    await click('开始录音');
    final owner = (await accountStorage.diaryOwner())!;
    final board = await accountStorage.authenticatedOwner(
      owner,
      (api, t) => api.languageProgress(t),
    );
    final ref = board.children.single.authorization;
    await inject(ref);
    await t.pump(const Duration(seconds: 6));
    await settle();
    expect(find.text('结束录音'), findsNothing);
    expect(await File(path!).exists(), false);
    await inject('resume-$ref');
    await t.pump(const Duration(seconds: 6));
    await settle();
    await practice('豆豆');
    await click('开始录音');
    await click('结束录音');
    await click('回放本次');
    expect(find.text('停止回放'), findsOneWidget);
    await inject(ref);
    await t.pump(const Duration(seconds: 6));
    await settle();
    expect(find.text('停止回放'), findsNothing);
    expect(await File(path!).exists(), false);
  });
}
