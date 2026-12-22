import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/startup/presentation/startup_screen.dart';

void main() {
  Future<void> start(
    WidgetTester t, {
    Future<Response> Function(Request)? onRequest,
    String? legacySettings,
    bool personal = false,
    Future<void>? gate,
  }) async {
    FlutterSecureStorage.setMockInitialValues({
      if (personal)
        'reminders.v1.YY0000000001': jsonEncode({
          'rules': [
            [false, 0, 0],
            [true, 0, 0, true, 0, 1440, false],
            [false, 0, 0],
          ],
          'seen': [],
        }),
      'yangyang.device.display.v1': ?legacySettings,
      if (onRequest != null) ...{
        IdentityRepository.sessionKey: 'fixture',
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode("fixture"))}:YY0000000001',
      },
    });
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    var seeded = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        if (seeded) await gate;
        return dir.path;
      },
    );
    if (gate != null) {
      const id = 'YY0000000001';
      Future<bool> verify() async => true;
      final row = (await todoRows(id, append: '旧账号标题', verify: verify)).first;
      await todoDue(id, row.id, DateTime.now().millisecondsSinceEpoch, verify);
      seeded = true;
    }
    final client = MockClient(onRequest ?? (_) async => fail('未登录时不应请求网络'));
    addTearDown(client.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWithValue(
            IdentityRepository(
              ApiClient(Transport(client)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: const YangYangApp(),
      ),
    );
    await t.pump();
  }

  for (final hasSession in [false, true]) {
    testWidgets('真实入口禁止网络时自动切换，已有会话 $hasSession', (t) async {
      FlutterSecureStorage.setMockInitialValues({
        if (hasSession) ...{
          IdentityRepository.sessionKey: 'fixture',
          IdentityRepository.bindingKey:
              '${sha256.convert(utf8.encode("fixture"))}:YY0000000001',
        },
      });
      var clients = 0;
      await HttpOverrides.runZoned(
        () async {
          await t.pumpWidget(const ProviderScope(child: YangYangApp()));
          await t.pumpAndSettle();
          expect(find.byType(StartupScreen), findsNothing);
          expect(find.text(hasSession ? '私人日记' : '手机号登录'), findsOneWidget);
          expect(clients, hasSession ? 1 : 0);
        },
        createHttpClient: (_) {
          clients++;
          throw const SocketException('模拟离线');
        },
      );
    });
  }

  testWidgets('品牌首帧没有文案或入口，一秒内自动进入，返回不会重播', (t) async {
    await start(t);
    expect(find.byType(StartupScreen), findsOneWidget);
    expect(find.text('秧秧'), findsOneWidget);
    expect(find.textContaining('陪你成长'), findsNothing);
    for (final label in ['进入秧秧', '私人日记', '试用示例家庭']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.bySubtype<ButtonStyleButton>(), findsNothing);
    for (int i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(StartupScreen), findsNothing);
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.textContaining('孩子开通'), findsNothing);
    expect(find.textContaining('ID 登录'), findsNothing);
    expect(find.byType(BackButton), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(StartupScreen), findsNothing);
  });

  testWidgets('标准首页和日记无手动遮挡，个人空间直接显示应用锁', (t) async {
    await start(
      t,
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    void expectNoCover() {
      expect(find.byTooltip('一键遮挡'), findsNothing);
      expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
    }

    expect(find.text('今日待办'), findsOneWidget);
    expect(find.byTooltip('提醒与免打扰'), findsOneWidget);
    expectNoCover();
    await tap(find.byTooltip('个人空间'));
    expectNoCover();
    expect(find.widgetWithText(SwitchListTile, '应用锁'), findsOneWidget);
    for (final name in ['隐私与显示', '简明首页', '阅读显示', '增大字号', '高对比度']) {
      expect(find.text(name), findsNothing);
    }
    await tap(find.byType(BackButton));
    await tap(find.text('私人日记'));
    expectNoCover();
    expect(find.text('保存到本机'), findsOneWidget);
  });

  testWidgets('个人空间只复制当前秧秧 ID，剪贴板写入失败时可长按复制', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final writes = <Object?>[];
    var fail = false;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (fail) throw PlatformException(code: 'unavailable');
        writes.add(call.arguments);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await start(
      t,
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    final copy = find.byTooltip('复制秧秧 ID');
    expect(copy, findsOneWidget);
    expect(writes, isEmpty);
    await t.tap(copy);
    await t.pumpAndSettle();
    expect(writes, [
      {'text': 'YY0000000001'},
    ]);
    expect(find.text('已复制秧秧 ID'), findsOneWidget);
    fail = true;
    await t.tap(copy);
    await t.pumpAndSettle();
    expect(find.text('已复制秧秧 ID'), findsNothing);
    expect(find.text('复制失败，请长按秧秧 ID 手动复制。'), findsOneWidget);
    expect(find.widgetWithText(SelectableText, 'YY0000000001'), findsOneWidget);
    expect(writes, hasLength(1));
  });

  testWidgets('小屏大字下个人空间可设置应用锁，取消验证保持关闭', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    var verified = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) async => verified,
    );
    await start(
      t,
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('个人空间'));
    final lock = find.widgetWithText(SwitchListTile, '应用锁');
    expect(t.widget<SwitchListTile>(lock).value, isFalse);
    await tap(find.text('应用锁'));
    expect(t.widget<SwitchListTile>(lock).value, isFalse);
    verified = true;
    await tap(find.text('应用锁'));
    expect(t.widget<SwitchListTile>(lock).value, isTrue);
    await tap(find.text('应用锁'));
    expect(t.widget<SwitchListTile>(lock).value, isFalse);
    expect(MediaQuery.textScalerOf(t.element(lock)).scale(10), 20);
    expect(t.takeException(), isNull);
  });

  testWidgets('从旧版升级后切换应用锁，重启保留状态，取消验证不能关闭', (t) async {
    var verified = true;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/local_auth'),
      (call) async => verified,
    );
    await start(
      t,
      legacySettings: '14',
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    final app = t.widget<ProviderScope>(find.byType(ProviderScope));
    Future<void> restart() async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(app);
      await t.pumpAndSettle();
    }

    Future<void> tap(Finder finder) async {
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    expect(find.text('今日待办'), findsOneWidget);
    await tap(find.byTooltip('个人空间'));
    await tap(find.text('应用锁'));
    await restart();
    expect(find.text('秧秧已锁定'), findsOneWidget);
    expect(find.text('今日待办'), findsNothing);
    await tap(find.text('验证并查看'));
    await tap(find.byTooltip('个人空间'));
    verified = false;
    await tap(find.text('应用锁'));
    await restart();
    expect(find.text('秧秧已锁定'), findsOneWidget);
    verified = true;
    await tap(find.text('验证并查看'));
    await tap(find.byTooltip('个人空间'));
    await tap(find.text('应用锁'));
    await restart();
    expect(find.text('秧秧已锁定'), findsNothing);
    expect(find.text('今日待办'), findsOneWidget);
  });

  testWidgets('旧版启用三项显示偏好后升级到标准首页，小屏大字仍可打开日记、待办和纪念日', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await start(
      t,
      legacySettings: '14',
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    expect(find.text('简明首页'), findsNothing);
    expect(find.text('最近时光'), findsOneWidget);
    expect(find.text('我的助手'), findsOneWidget);
    expect(find.byTooltip('提醒与免打扰'), findsOneWidget);
    await t.ensureVisible(find.text('私人日记'));
    await t.pumpAndSettle();
    await t.tap(find.text('私人日记'));
    await t.pumpAndSettle();
    for (final name in ['待办', '纪念日']) {
      await t.tap(find.text(name));
      await t.pumpAndSettle();
      expect(find.text(name == '待办' ? '待办清单' : '纪念日历'), findsOneWidget);
    }
  });
  testWidgets('恢复会话只请求一次，进入当天首页', (t) async {
    var count = 0;
    await start(
      t,
      onRequest: (request) async {
        expect(request.url.path, '/v1/me');
        count++;
        return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
      },
    );
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byType(StartupScreen), findsOneWidget);
    expect(count, 1, reason: '展示品牌页期间就开始核验，避免再闪过一次加载页');
    await t.pumpAndSettle();
    expect(count, 1);
    expect(find.text('今天还没有到期的待办'), findsOneWidget);
    expect(find.text('欢迎回来，A'), findsOneWidget);
    expect(find.text('今日待办'), findsOneWidget);
    expect(find.text('我的助手'), findsOneWidget);
    expect(find.text('最近时光'), findsOneWidget);
    expect(find.text('申请注销'), findsNothing);
    expect(find.text('手机号登录'), findsNothing);
  });

  testWidgets('离线授权时反复前台核对同一窗口只发一次', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var sent = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/reminders'),
      (call) async {
        if (call.method == 'show') sent++;
        return true;
      },
    );
    await start(
      t,
      personal: true,
      gate: Future.value(),
      onRequest: (_) async => throw const SocketException('离线'),
    );
    await t.pumpAndSettle();
    expect(sent, 1);
    await t.tap(find.byTooltip('提醒与免打扰'));
    await t.pumpAndSettle();
    expect(sent, 1);
    final raw = await const FlutterSecureStorage().read(
      key: 'reminders.v1.YY0000000001',
    );
    expect(jsonDecode(raw!)['seen'], hasLength(1));
    expect(raw, isNot(contains('旧账号标题')));
  });

  testWidgets('断网冷启动拒绝通知仍能查看本人到期，换号收起', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/reminders'),
      (call) async => call.method == 'clear' ? null : false,
    );
    await start(
      t,
      gate: Future.value(),
      onRequest: (_) async => throw const SocketException('离线'),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('提醒与免打扰'));
    await t.pumpAndSettle();
    await t.tap(find.text('允许系统通知'));
    await t.pumpAndSettle();
    expect(find.textContaining('应用内仍可查看'), findsOneWidget);
    final entry = find.text('本人规则与到期事项');
    await t.ensureVisible(entry);
    await t.tap(entry);
    await t.pumpAndSettle();
    expect(find.text('旧账号标题'), findsOneWidget);
    await const FlutterSecureStorage().write(
      key: IdentityRepository.sessionKey,
      value: 'other',
    );
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('旧账号标题'), findsNothing);
  });

  for (final changeAccount in [false, true]) {
    testWidgets('首页读取期间撤销绑定或换号，晚到结果不可见 $changeAccount', (t) async {
      final gate = Completer<void>();
      await start(
        t,
        gate: gate.future,
        onRequest: (_) async =>
            Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
      );
      await t.pumpAndSettle();
      expect(find.text('正在读取本机记录…'), findsWidgets);
      const vault = FlutterSecureStorage();
      await vault.delete(key: IdentityRepository.bindingKey);
      if (changeAccount) {
        await vault.write(key: IdentityRepository.sessionKey, value: 'other');
        IdentityRepository.sessionRevision.value++;
      }
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text('旧账号标题'), findsNothing);
      expect(find.textContaining('今天记录'), findsNothing);
      expect(find.text('今天还没有到期的待办'), findsNothing);
      expect(find.text('未能读取本机记录，点此重试'), findsWidgets);
    });
  }

  testWidgets('首页先按授权过滤再统计，预览只取三项', (t) async {
    await start(t);
    Future<bool> verify() async => true;
    final day = DateTime(2026, 12, 21);
    for (final title in ['共享缓存', '一', '二', '三', '四']) {
      final row = (await todoRows('禾', append: title, verify: verify)).first;
      await todoDue('禾', row.id, day.millisecondsSinceEpoch, verify);
      if (title == '共享缓存') {
        await todoState('禾', row.id, 'sent', verify);
      }
    }
    for (final kind in ['今天', '补记', '回收站']) {
      await diaryRows(
        '禾',
        append: {
          'author': '禾',
          'subject': kind,
          'date': false,
          'time': day.toIso8601String(),
          if (kind == '补记') 'occurredAt': '2026-12-20T12:00:00',
          if (kind == '回收站') 'trashedAt': day.toIso8601String(),
        },
      );
    }
    final data = await homeSummary('禾', day);
    expect(data.todayRecords, 1);
    expect(data.todayTodos, 4);
    expect(data.todos.map((e) => e.title), ['一', '二', '三']);
    expect(data.recent.map((e) => e.subject), ['补记', '今天']);
    expect((await homeSummary('远', day)).todayTodos, 0);
  });

  testWidgets('慢网不阻塞闪屏，恢复失败能打开本机入口或重试', (t) async {
    final response = Completer<Response>();
    await start(t, onRequest: (_) => response.future);
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    expect(find.byType(StartupScreen), findsNothing);
    expect(find.text('私人日记'), findsOneWidget);
    response.complete(Response('{"code":"network"}', 503));
    await t.pumpAndSettle();
    expect(find.text('重新连接'), findsOneWidget);
    expect(find.text('私人日记'), findsOneWidget);
    await t.ensureVisible(find.text('私人日记'));
    await t.pumpAndSettle();
    await t.tap(find.text('私人日记'));
    await t.pumpAndSettle();
    expect(
      find.text('保存到本机'),
      findsOneWidget,
      reason: t.widgetList<Text>(find.byType(Text)).map((e) => e.data).join(),
    );
  });

  testWidgets('小屏使用两倍字号可进入个人空间，退出清空首页并留在登录页', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    await start(
      t,
      onRequest: (r) async {
        if (r.method == 'DELETE') return Response('', 204);
        return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
      },
    );
    await t.pumpAndSettle();
    expect(find.text('今日待办'), findsOneWidget);
    await t.tap(find.byTooltip('个人空间'));
    await t.pumpAndSettle();
    expect(find.text('YY0000000001'), findsOneWidget);
    final copy = find.byTooltip('复制秧秧 ID');
    await t.ensureVisible(copy);
    await t.pumpAndSettle();
    expect(copy.hitTestable(), findsOneWidget);
    await t.ensureVisible(find.text('退出此设备'));
    await t.pumpAndSettle();
    await t.tap(find.text('退出此设备'));
    await t.pumpAndSettle();
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.text('今日待办'), findsNothing);
    expect(find.byType(StartupScreen), findsNothing);
  });

  testWidgets('进入家人时会话失效，直接返回登录页且不重播品牌页', (t) async {
    var expired = false;
    await start(
      t,
      onRequest: (request) async {
        if (!expired && request.url.path == '/v1/me') {
          return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
        }
        expired = true;
        return Response('{"code":"sign_in_required"}', 401);
      },
    );
    await t.pumpAndSettle();
    await t.tap(find.text('家人'));
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 80));
      expect(find.byType(StartupScreen), findsNothing);
    }
    await t.pumpAndSettle();
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.text('今日待办'), findsNothing);
  });

  testWidgets('会话失效，清除旧身份后自动显示登录', (t) async {
    await start(
      t,
      onRequest: (_) async => Response('{"code":"sign_in_required"}', 401),
    );
    await t.pumpAndSettle();
    expect(find.text('手机号登录'), findsOneWidget);
    expect(find.text('私人日记'), findsNothing);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  testWidgets('两倍字号下旋转，名称完整，横屏插画贴底，登录表单可滚动', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    t.view.physicalSize = const Size(320, 568);
    await start(t);
    for (final size in [
      const Size(320, 568),
      const Size(568, 320),
      const Size(920, 414),
    ]) {
      t.view.physicalSize = size;
      await t.pump();
      final rect = t.getRect(find.text('秧秧'));
      expect((Offset.zero & size).intersect(rect), rect);
      expect(
        t.getBottomRight(find.image(const AssetImage('assets/fields.png'))),
        Offset(size.width, size.height),
      );
    }
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('登录'));
    expect(t.takeException(), isNull);
  });
}
