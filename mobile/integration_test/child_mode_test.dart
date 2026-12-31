import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:yangyang/features/child_mode.dart';
import 'package:yangyang/features/playlist.dart';
import 'package:yangyang/features/soothing.dart' show wave;
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/account_storage.dart';
import 'package:yangyang/main.dart' as app;

class _Auth extends LocalAuthPlatform {
  bool ok = false;
  @override
  Future<bool> authenticate({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    AuthenticationOptions options = const AuthenticationOptions(),
  }) async => ok;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('儿童模式隔离', (t) async {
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

    const phase = int.fromEnvironment('PHASE');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final auth = _Auth();
    final old = LocalAuthPlatform.instance;
    LocalAuthPlatform.instance = auth;
    addTearDown(() => LocalAuthPlatform.instance = old);
    app.main();
    await settle();
    Future<void> click(String label) => tap(find.text(label));
    Future<void> wait(String text) async {
      for (int i = 0; i < 100 && find.text(text).evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text(text), findsOneWidget);
    }

    if (phase == 3) {
      if (find.text('手机号登录').evaluate().isEmpty) await logout();
      await login(fixture);
      await click('家庭播单');
      await click('儿童模式');
      await tap(find.textContaining('豆豆'));
      await wait('2025-12-31 · 合计 30 分钟');
      await click('认字课程 · 乙');
      await click('15 分钟后休息');
      await tap(find.text('1 分钟后休息').last);
      auth.ok = true;
      await click('验证并进入儿童模式');
      await wait('认字课程');
      expect(find.text('小船故事'), findsNothing);
      await click('认字课程');
      await wait('正在播放 · 认字课程');
      await wait('播放结束');
      for (
        int i = 0;
        i < 65 && find.textContaining('该休息').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(find.textContaining('该休息'), findsOneWidget);
      expect(find.text('认字课程'), findsNothing);
      await click('家长验证退出');
      await settle();
      await logout();
      return;
    }
    if (phase == 1) {
      if (find.text('家长验证退出').evaluate().isNotEmpty) {
        auth.ok = true;
        await click('家长验证退出');
        auth.ok = false;
      }
      if (find.text('手机号登录').evaluate().isEmpty) await logout();
      await login(fixture);
      await click('家庭播单');
      final s = t.state<PlaylistState>(find.byType(Playlist));
      final data = Int16List(22050 * 4);
      for (int i = 0; i < data.length; i++) {
        data[i] = i % 97 - 48;
      }
      final audio = base64Encode(
        wave(data.buffer.asUint8List()).buffer.asUint8List(),
      );
      await s.save([
        Track('小船故事', '甲', 0, null, audio: audio)..note = '私人笔记',
        Track('认字课程', '乙', 0, null, audio: audio),
      ]);
      await settle();
      await click('儿童模式');
      await tap(find.textContaining('豆豆'));
      await click('小船故事 · 甲');
      await click('认字课程 · 乙');
      await click('认字课程 · 乙');
      Future<void> add(String device, String time, String minutes) async {
        for (final (i, v) in [device, '2025-12-31 $time', minutes].indexed) {
          final field = find
              .descendant(
                of: find.byType(ChildSetup),
                matching: find.byType(TextField),
              )
              .at(i);
          await t.ensureVisible(field);
          await t.enterText(field, v);
        }
        await click('登记时长');
      }

      await add('甲', '09:00', '10');
      await add('乙', '09:10', '15');
      await add('乙', '09:10', '15');
      expect(find.textContaining('已经登记过'), findsOneWidget);
      await add('乙', '09:05', '15');
      expect(find.textContaining('合计 25 分钟'), findsOneWidget);
      await click('已核对，合并重叠时间');
      await add('甲', '23:55', '10');
      expect(find.text('2026-01-01 · 合计 5 分钟'), findsOneWidget);
      await click('验证并进入儿童模式');
      expect(find.byType(ChildSetup), findsOneWidget);
      auth.ok = true;
      await click('验证并进入儿童模式');
    }
    await wait('小船故事');
    expect(find.textContaining('私人笔记', skipOffstage: false), findsNothing);
    expect(find.textContaining('认字课程', skipOffstage: false), findsNothing);
    await click('小船故事');
    await wait('正在播放 · 小船故事');
    await wait('播放结束');
    expect(find.text('停止播放'), findsNothing);
    await t.binding.handlePopRoute();
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(
        const MethodCall('pushRouteInformation', {'location': '/children'}),
      ),
      (_) {},
    );
    await settle();
    expect(find.text('家庭播单', skipOffstage: false), findsNothing);
    auth.ok = false;
    await click('家长验证退出');
    expect(find.text('家长验证退出'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await wait('小船故事');
    if (phase == 1) return;
    IdentityRepository.receiptScope.value++;
    await settle();
    expect(find.text('小船故事'), findsNothing);
    auth.ok = true;
    await click('家长验证退出');
    await settle();
    await logout();
    await login(fixture + 2);
    await click('家庭播单');
    expect(t.state<PlaylistState>(find.byType(Playlist)).tracks, isEmpty);
    await click('儿童模式');
    await wait('暂无可代管档案');
    expect(find.textContaining('合计'), findsNothing);
  });
}
