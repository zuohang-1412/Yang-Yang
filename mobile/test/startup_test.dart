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
import 'package:yangyang/features/local_draft.dart';
import 'package:yangyang/features/startup/presentation/startup_screen.dart';

void main() {
  Future<void> start(
    WidgetTester t, {
    Future<Response> Function(Request)? onRequest,
    MethodChannel? localModel,
    String? legacySettings,
    bool personal = false,
    bool localFixture = false,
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
    final dir = !localFixture
        ? Directory.systemTemp.createTempSync()
        : createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    var seeded = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async {
        if (seeded) await gate;
        return dir.path;
      },
    );
    if (gate != null && (localFixture || !serverRecordsEnabled)) {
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
          localDraftProvider.overrideWithValue(localModel),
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

  if (serverRecordsEnabled) {
    testWidgets('首页显示今日内容，从新建和我的打开工具', (t) async {
      t.view.physicalSize = const Size(320, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await start(
        t,
        onRequest: (r) async => r.url.path == '/v1/me'
            ? Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200)
            : Response('{"items":[],"history":[]}', 200),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      expect(find.text('今日待办'), findsOneWidget);
      expect(find.text('最近时光'), findsOneWidget);
      for (final label in [
        '记一笔 · 语音记小事',
        '记一笔 · 本机票据',
        '小家 · 运动',
        '小家 · 个人工具',
        '调整常用入口',
        '按人选择首页',
        '常用记录',
      ]) {
        expect(find.text(label), findsNothing);
      }
      await tap(find.byKey(const ValueKey('quick-add')));
      for (final kind in ['diary', 'todo', 'money', 'health']) {
        expect(find.byKey(ValueKey('create-$kind')), findsOneWidget);
      }
      for (final name in ['语音记录', '语音输入', '票据识别', '常用记录']) {
        expect(find.text(name), findsNothing);
      }
      await tap(find.byTooltip('关闭'));
      await tap(find.text('我的'));
      for (final target in {
        '运动计划': '我的运动计划',
        '个人工具': '个人工具',
        '首页设置': '首页设置',
      }.entries) {
        await tap(find.text(target.key));
        expect(find.text(target.value), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('我的'), findsWidgets);
      }
      expect(t.takeException(), isNull);
    });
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
      localFixture: true,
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
    await tap(
      serverRecordsEnabled ? find.text('首页').last : find.byTooltip('返回首页'),
    );
    expect(find.text('私人日记'), findsNothing);
    await tap(find.text('时光'));
    if (serverRecordsEnabled) {
      await tap(find.byKey(const ValueKey('quick-add')));
      await tap(find.byKey(const ValueKey('create-diary')));
    } else {
      await tap(find.byTooltip('写日记'));
    }
    expectNoCover();
    expect(find.text(serverRecordsEnabled ? '保存' : '保存到本机'), findsOneWidget);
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
    await tap(find.text('验证并开启'));
    expect(t.widget<SwitchListTile>(lock).value, isFalse);
    verified = true;
    await tap(find.text('应用锁'));
    await tap(find.text('验证并开启'));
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
    await tap(find.text('验证并开启'));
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
      localFixture: true,
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    expect(find.text('简明首页'), findsNothing);
    expect(find.text('最近时光'), findsOneWidget);
    expect(find.text('我的助手'), findsOneWidget);
    expect(find.byTooltip('提醒与免打扰'), findsOneWidget);
    await t.tap(find.text('时光'));
    await t.pumpAndSettle();
    if (serverRecordsEnabled) {
      for (final entry in ['diary', 'todo', 'anniversary']) {
        await t.tap(find.byKey(const ValueKey('quick-add')));
        await t.pumpAndSettle();
        final item = find.byKey(ValueKey('create-$entry'));
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pumpAndSettle();
        expect(switch (entry) {
          'diary' => find.byKey(const ValueKey('entryBody')),
          'todo' => find.text('保存待办'),
          _ => find.text('纪念日名称'),
        }, findsOneWidget);
        await t.tap(find.byTooltip('返回'));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('quick-add')), findsOneWidget);
      }
      return;
    }
    await t.tap(find.byTooltip('写日记'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    for (final name in ['待办', '纪念日']) {
      await t.tap(find.text(name));
      await t.pumpAndSettle();
      expect(
        name == '待办' ? find.byTooltip('新建待办') : find.text('纪念日历'),
        findsOneWidget,
      );
    }
  });
  testWidgets('恢复会话只请求一次，进入当天首页', (t) async {
    var count = 0;
    await start(
      t,
      onRequest: (request) async {
        if (request.url.path == '/v1/me/records/overview') {
          return Response('{"todayTasks":0,"tasks":[],"recent":[]}', 200);
        }
        if (request.url.path == '/v1/partner-invitations') {
          return Response('{"items":[],"history":[]}', 200);
        }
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
    expect(find.text('今天还没有待办'), findsOneWidget);
    expect(find.textContaining('，A'), findsOneWidget);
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
      localFixture: true,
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
      localFixture: true,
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
        onRequest: (r) async {
          if (r.url.path == '/v1/me/records/overview') {
            await gate.future;
            return Response.bytes(
              utf8.encode(
                jsonEncode({
                  'todayTasks': 1,
                  'tasks': [
                    {
                      'record': 'todo',
                      'title': '旧账号标题',
                      'dueMs': 0,
                      'past': '',
                    },
                  ],
                  'recent': [
                    {
                      'subject': '旧日记',
                      'when': DateTime.now().toIso8601String(),
                      'appointment': false,
                    },
                  ],
                }),
              ),
              200,
            );
          }
          return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
        },
      );
      await t.pumpAndSettle();
      expect(find.text('正在读取记录…'), findsWidgets);
      const vault = FlutterSecureStorage();
      await vault.delete(key: IdentityRepository.bindingKey);
      if (changeAccount) {
        await vault.write(key: IdentityRepository.sessionKey, value: 'other');
        IdentityRepository.sessionRevision.value++;
      }
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text('旧账号标题'), findsNothing);
      expect(find.textContaining('旧日记'), findsNothing);
      expect(find.textContaining('今天记录'), findsNothing);
      expect(find.text('今天还没有待办'), findsNothing);
      expect(find.text('未能读取记录，点此重试'), findsWidgets);
    });
  }

  testWidgets('首页先按授权过滤再统计，预览只取三项', (t) async {
    await start(t, localFixture: true);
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
    if (serverRecordsEnabled) {
      expect(find.byKey(const ValueKey('entryBody')), findsNothing);
      expect(find.byType(RawImage), findsNothing);
    }
    expect(
      find.text(serverRecordsEnabled ? '无法打开日记，请稍后重试' : '保存到本机'),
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
    await t.tap(find.text('确认退出'));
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

  Future<void> dailyStart(WidgetTester t, {MethodChannel? model}) async {
    await start(
      t,
      localModel: model,
      localFixture: true,
      onRequest: (r) async {
        if (r.url.path == '/v1/me/records/overview') {
          expectSync(r.method, 'POST');
          // 账号首页按日期取摘要，测试用同一临时库中的实际待办返回结果。
          final window = jsonDecode(r.body);
          final tasks = [
            for (final row in await todoRows('YY0000000001'))
              if (row.mine == 0 &&
                  row.peer == 0 &&
                  row.due >= window['startMs'] &&
                  row.due < window['endMs'])
                {
                  'record': row.id,
                  'title': row.title,
                  'dueMs': row.due,
                  'past': row.past,
                },
          ];
          return Response.bytes(
            utf8.encode(
              jsonEncode({
                'todayTasks': tasks.length,
                'tasks': tasks,
                'recent': [],
              }),
            ),
            200,
          );
        }
        expectSync(r.method, 'GET');
        if (r.url.path == '/v1/me') {
          return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
        }
        return Response('{"items":[],"history":[]}', 200);
      },
    );
    await t.pumpAndSettle();
  }

  testWidgets('时光只展示记录，日记跨栏前选择继续或放弃', (t) async {
    await dailyStart(t);
    await t.tap(find.text('时光'));
    await t.pumpAndSettle();
    expect(find.byTooltip('搜索时光'), findsOneWidget);
    expect(find.text('纪念日'), findsNothing);
    expect(find.byTooltip('新建待办'), findsNothing);
    if (serverRecordsEnabled) {
      await t.tap(find.byKey(const ValueKey('quick-add')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('create-diary')));
    } else {
      await t.tap(find.byTooltip('写日记'));
    }
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('entryBody')), '未保存的内容');
    await t.tap(serverRecordsEnabled ? find.byTooltip('返回') : find.text('待办'));
    await t.pumpAndSettle();
    await t.tap(find.text('继续编辑'));
    await t.pumpAndSettle();
    expect(find.text('未保存的内容'), findsOneWidget);
    await t.tap(serverRecordsEnabled ? find.byTooltip('返回') : find.text('待办'));
    await t.pumpAndSettle();
    await t.tap(find.text('放弃修改'));
    await t.pumpAndSettle();
    if (serverRecordsEnabled) {
      expect(find.byTooltip('搜索时光'), findsOneWidget);
      expect(find.byKey(const ValueKey('entryBody')), findsNothing);
    } else {
      expect(find.byTooltip('新建待办'), findsOneWidget);
      expect(find.byTooltip('搜索时光'), findsNothing);
    }
    expect(find.byTooltip('写日记'), findsNothing);
    expect(find.text('未保存的内容'), findsNothing);
  });
  testWidgets('待办指定日期、首页整理清单、完成后同步回待办', (t) async {
    await dailyStart(t);
    Future<void> touch(Finder finder) async {
      await t.ensureVisible(finder);
      await t.pumpAndSettle();
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    if (serverRecordsEnabled) {
      await touch(find.byKey(const ValueKey('quick-add')));
      await touch(find.byKey(const ValueKey('create-todo')));
    } else {
      await touch(find.text('待办'));
      await touch(find.byTooltip('新建待办'));
    }
    await t.enterText(find.byType(TextField), '给花浇水');
    await touch(find.text('保存待办'));
    expect(find.text('给花浇水'), findsOneWidget);
    expect(find.text('刷新指派'), findsNothing);
    if (serverRecordsEnabled) {
      await touch(find.byKey(const ValueKey('filter-date')));
      await touch(find.byKey(const ValueKey('date-yesterday')));
      expect(find.text('给花浇水'), findsNothing);
      await touch(find.byKey(const ValueKey('filter-date')));
      await touch(find.byKey(const ValueKey('date-today')));
    } else {
      expect(find.text('今天'), findsNothing);
      expect(find.text('全部'), findsNothing);
      expect(find.text('家庭日程与指派'), findsOneWidget);
      final today = DateTime.now();
      final another = today.day == 1 ? 2 : 1;
      await touch(find.byTooltip('按日期'));
      await touch(find.text('$another').last);
      await touch(find.text('确定'));
      expect(find.text('给花浇水'), findsNothing);
      await touch(find.byTooltip('按日期'));
      await touch(find.text('${today.day}').last);
      await touch(find.text('确定'));
    }
    expect(find.text('给花浇水'), findsOneWidget);
    await touch(find.text('首页'));
    await touch(find.text('整理今天的 1 项待办'));
    await touch(find.text('预览清单'));
    expect(find.textContaining('□ 18:00'), findsOneWidget);
    await touch(find.byTooltip('关闭'));
    await touch(find.byTooltip('完成 · 给花浇水'));
    expect(find.text('给花浇水'), findsNothing);
    await touch(find.text(serverRecordsEnabled ? '全部待办' : '待办'));
    expect(find.text('已完成'), findsOneWidget);
    expect(find.textContaining('给花浇水'), findsWidgets);
    if (serverRecordsEnabled) {
      await touch(find.text('给花浇水'));
      expect(find.text('已完成 · 未指派'), findsOneWidget);
      expect(find.text('撤销完成 · 给花浇水'), findsOneWidget);
    }
  });

  testWidgets('助手起草与改期在本机完成，取消确认不写入，保存一次后回首页', (t) async {
    await dailyStart(t);
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.text('我的助手'));
    expect(find.text('助手权限中心'), findsNothing);
    expect(find.text('按操作确认（模拟）'), findsNothing);
    await t.enterText(find.byType(TextField), '明天 11:00 去公园');
    expect(find.text('自由对话'), findsNothing);
    expect(find.byTooltip('助手设置'), findsNothing);
    expect(find.text('明天 11:00 去公园'), findsOneWidget);
    await tap(find.byTooltip('发送'));
    expect(find.text('去公园'), findsOneWidget);
    await t.enterText(find.byType(TextField), '改到下午三点半');
    await tap(find.byTooltip('发送'));
    expect(find.textContaining('15:30'), findsOneWidget);
    await tap(find.text('核对并保存'));
    await tap(find.byTooltip('关闭'));
    expect(await todoRows('YY0000000001'), isEmpty);
    await tap(find.text('核对并保存'));
    await tap(find.text('保存待办'));
    final rows = await todoRows('YY0000000001');
    expect(rows.single.title, '去公园');
    final due = DateTime.fromMillisecondsSinceEpoch(rows.single.due);
    expect((due.hour, due.minute), (15, 30));
    expect(find.text('已加入个人待办'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('今日待办'), findsOneWidget);
  });

  testWidgets('小屏大字下输入保留，切换账号移除助手内容', (t) async {
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    await dailyStart(t);
    await t.ensureVisible(find.text('我的助手'));
    await t.pumpAndSettle();
    await t.tap(find.text('我的助手'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '明早买菜');
    await t.pumpAndSettle();
    expect(find.text('明早买菜'), findsOneWidget);
    expect(find.text('快捷建议'), findsNothing);
    IdentityRepository.sessionRevision.value++;
    await t.pumpAndSettle();
    expect(find.text('明早买菜'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('助手仅发送当次对话至设备，普通聊天不转成任务，换号丢弃迟到结果', (t) async {
    const channel = MethodChannel('yangyang/conversation');
    final prompts = <String>[];
    final delayed = Completer<String>();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      c,
    ) async {
      if (c.method == 'available') return true;
      expect(c.method, 'reply');
      prompts.add(c.arguments as String);
      return prompts.length == 1 ? '你想聊聊今天的事吗？' : delayed.future;
    });
    await dailyStart(t, model: channel);
    await t.ensureVisible(find.text('我的助手'));
    await t.tap(find.text('我的助手'));
    await t.pumpAndSettle();
    for (final label in [
      '快捷建议',
      '自由对话',
      '整理今日清单',
      '查邀请进度',
      '个人空间',
      '我和家人的信息',
      '助手设置',
    ]) {
      expect(find.text(label), findsNothing);
    }
    for (final msg in ['我今天很开心', '和好朋友见面了']) {
      await t.enterText(find.byType(TextField), msg);
      await t.tap(find.byTooltip('发送'));
      await t.pumpAndSettle();
      expect(find.text('个人待办草稿'), findsNothing);
    }
    expect(prompts.first, '我说：我今天很开心');
    expect(prompts.last, contains('你想聊聊今天的事吗'));
    expect(prompts.last, isNot(contains('YY0000000001')));
    IdentityRepository.sessionRevision.value++;
    delayed.complete('上个账号的内容');
    await t.pumpAndSettle();
    expect(find.text('上个账号的内容'), findsNothing);
    expect(find.text('我今天很开心'), findsNothing);
    expect(await todoRows('YY0000000001'), isEmpty);
  });

  testWidgets('私人记录另行分享，取消与名单变化不写入，确认仅发预览的文字给同一家人', (t) async {
    const owner = 'YY0000000001';
    var version = 1;
    var trusted = false;
    final sent = <Map>[];
    final stopped = <Map>[];
    await start(
      t,
      localFixture: true,
      onRequest: (r) async {
        Response ok(Object body) =>
            Response.bytes(utf8.encode(jsonEncode(body)), 200);
        if (r.url.path == '/v1/me') {
          return ok({'nickname': '小禾', 'yangyangId': owner});
        }
        if (r.url.path == '/v1/families') {
          return ok({
            'items': [
              for (final n in [2, 3])
                {
                  'familyId': 'family-0$n',
                  'name': '家庭$n',
                  'rosterVersion': version,
                  'children': [],
                  'members': [
                    {
                      'relation': 'me',
                      'profile': {'nickname': '小禾', 'yangyangId': owner},
                    },
                    {
                      'relation': 'parent',
                      'profile': {
                        'nickname': '家人$n',
                        'yangyangId': 'YY000000000$n',
                      },
                    },
                  ],
                },
            ],
          });
        }
        if (r.url.path == '/v1/devices') {
          if (r.method == 'POST') {
            expect(jsonDecode(r.body), {
              'password': 'fictional-test-password',
              'recover': true,
              'code': 'testcode',
            });
            trusted = true;
          }
          final device = {
            'sessionId': 'device-session',
            'device': 'ios',
            'code': trusted ? '' : 'testcode',
            'trusted': trusted,
          };
          return ok(
            r.method == 'POST'
                ? device
                : {
                    'here': device,
                    'others': [],
                    'pending': [],
                    'canRecover': !trusted,
                  },
          );
        }
        if (r.url.path == '/v1/life/check') {
          if (!trusted) {
            return Response('{"code":"trusted_device_required"}', 409);
          }
          return ok(jsonDecode(r.body));
        }
        if (r.url.path == '/v1/life' && r.method == 'POST') {
          sent.add(jsonDecode(utf8.decode(r.bodyBytes)));
          return ok({'items': [], 'scopes': []});
        }
        if (r.url.path == '/v1/life/stop') {
          final command = jsonDecode(r.body) as Map;
          stopped.add(command);
          return ok({'record': command['record'], 'shareGeneration': 1});
        }
        return ok({'items': [], 'history': []});
      },
    );
    await t.pumpAndSettle();
    Future<void> hit(Finder f) async {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await hit(find.text('时光'));
    if (serverRecordsEnabled) {
      await hit(find.byTooltip('新建'));
      await hit(find.text('日记'));
    } else {
      await hit(find.byTooltip('写日记'));
    }
    expect(find.text('切换家庭'), findsNothing);
    await t.enterText(find.byKey(const ValueKey('entryBody')), '独立保存的测试记录');
    await hit(find.text(serverRecordsEnabled ? '保存' : '保存到本机'));
    if (serverRecordsEnabled) await hit(find.text('未命名日记'));
    expect((await diaryRows(owner)).single['recipients'], isNull);
    await hit(find.text(serverRecordsEnabled ? '管理分享' : '分享给家人'));
    await hit(find.text('家人2'));
    await hit(find.text('预览分享（1 人）'));
    expect(sent, isEmpty);
    expect((await diaryRows(owner)).single['recipients'], isNull);
    await hit(find.text('前往验证设备'));
    await hit(find.text('恢复本机同步'));
    await t.enterText(find.byType(TextField).last, 'fictional-test-password');
    await hit(find.text('验证并开通'));
    expect(find.text('本机已获准同步'), findsOneWidget);
    Navigator.of(t.element(find.text('我的设备'))).pop();
    await t.pumpAndSettle();

    for (var i = 0; i < 3; i++) {
      await hit(find.text(serverRecordsEnabled ? '管理分享' : '分享给家人'));
      await hit(find.text('家人2'));
      expect(
        t
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, '家人3'),
            )
            .onChanged,
        isNull,
      );
      await hit(find.text('预览分享（1 人）'));
      if (i == 1) version++;
      await hit(i == 0 ? find.byType(CloseButton) : find.text('确认分享'));
      if (i < 2) {
        expect(sent, isEmpty);
        expect((await diaryRows(owner)).single['recipients'], isNull);
      }
    }
    expect(sent.single['content'], contains('独立保存的测试记录'));
    expect(sent.single['family'], 'family-02');
    expect(sent.single['readers'], [
      {'publicId': 'YY0000000002'},
    ]);
    final row = (await diaryRows(owner)).single;
    expect(row['author'], owner);
    expect(row['journalFamily'], isNull);
    expect(row['textPending'], isNull);
    expect(row['textSharedVersion'], row['version'] ?? 0);
    expect(find.text('已分享给家人2'), findsOneWidget);

    for (final confirm in [false, true]) {
      await hit(find.text('管理分享'));
      expect(find.text('分享详情'), findsOneWidget);
      expect(find.text('确认分享'), findsNothing);
      await hit(find.text('停止分享'));
      await hit(find.text(confirm ? '确认停止分享' : '取消'));
      if (!confirm) expect(stopped, isEmpty);
    }
    expect(stopped.single, {
      'author': owner,
      'record': row['id'],
      'shareGeneration': 0,
    });
    expect(sent, hasLength(1));
    final retained = (await diaryRows(owner)).single;
    expect(retained['body'], '独立保存的测试记录');
    expect(retained['textSharingStopped'], isTrue);
    expect(retained['recipients'], isNull);
    expect(retained['textSharedVersion'], isNull);
    expect(
      find.text('管理分享'),
      serverRecordsEnabled ? findsOneWidget : findsNothing,
    );
    for (final confirm in [false, true]) {
      await hit(find.text(serverRecordsEnabled ? '管理分享' : '分享给家人'));
      expect(
        t
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, '家人2'),
            )
            .value,
        isFalse,
      );
      await hit(find.text('家人3'));
      await hit(find.text('预览分享（1 人）'));
      expect(sent, hasLength(1));
      await hit(confirm ? find.text('确认分享') : find.byType(CloseButton));
      if (!confirm) {
        expect((await diaryRows(owner)).single['recipients'], isNull);
      }
    }
    expect(sent, hasLength(2));
    expect(sent.last['shareGeneration'], 1);
    expect(sent.last['record'], row['id']);
    expect(sent.last['readers'], [
      {'publicId': 'YY0000000003'},
    ]);
    expect(find.text('已分享给家人3'), findsOneWidget);
    final reshared = (await diaryRows(owner)).single;
    expect(reshared['textSharingStopped'], isNull);
    expect(reshared['textPending'], isNull);
    expect(reshared['textSharedVersion'], 0);
  });

  testWidgets('家人日记直接进入时间线并在暂停接收后移除', (t) async {
    const owner = 'YY0000000001';
    const family = 'fixture-family';
    var enabled = false;
    var shared = false;
    Map<String, Object> scope() => {
      'session': 'session-a',
      'device': 'ios',
      'account': owner,
      'family': family,
      'name': '我们的小家',
      'member': 'member-a',
      'revision': 1,
      'generation': enabled ? 1 : 0,
      'enabled': enabled,
    };

    await start(
      t,
      localFixture: true,
      onRequest: (r) async {
        Object response = {'items': [], 'history': []};
        switch (r.url.path) {
          case '/v1/me':
            response = {'nickname': '小禾', 'yangyangId': owner};
          case '/v1/life':
            response = {
              'scopes': [scope()],
              'items': [
                if (enabled && shared)
                  {
                    'family': family,
                    'record': 'share-record',
                    'version': 0,
                    'content':
                        '日记 · ${DateTime.now().toIso8601String().split('T').first}T15:19:12.540364\n今天做了一只纸风筝',
                    'incoming': true,
                    'peer': '阿远 · YY0000000003 · 我们的小家 (fixture)',
                  },
              ],
            };
          case '/v1/photos/media':
            response = {'here': 'session-a', 'devices': [], 'items': []};
          case '/v1/life/scope':
            expect(jsonDecode(r.body), {...scope(), 'enabled': !enabled});
            enabled = !enabled;
            response = scope();
        }
        return Response.bytes(utf8.encode(jsonEncode(response)), 200);
      },
    );
    await t.pumpAndSettle();

    Future<void> hit(Finder finder) async {
      await t.ensureVisible(finder);
      await t.tap(finder);
      await t.pumpAndSettle();
    }

    await hit(find.text('时光'));
    expect(find.textContaining('今天做了一只纸风筝'), findsNothing);
    expect(find.text('停止本机接收'), findsNothing);
    await hit(find.byTooltip('更多时光选项'));
    await hit(find.text('分享接收设置'));
    expect(enabled, isFalse);
    await hit(find.text('开启接收'));
    expect(enabled, isTrue);

    shared = true;
    await t.pump(const Duration(seconds: 9));
    await t.pumpAndSettle();
    if (serverRecordsEnabled) await hit(find.text('未命名日记'));
    expect(find.text('阿远分享给你'), findsOneWidget);
    expect(find.textContaining('今天做了一只纸风筝'), findsOneWidget);
    expect(find.textContaining('YY0000000003'), findsNothing);
    expect(find.textContaining('540364'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    if (serverRecordsEnabled) {
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await hit(find.byTooltip('按分类'));
      await hit(find.text('相册'));
      expect(find.text('未命名日记'), findsNothing);
      await hit(find.byTooltip('按分类'));
      await hit(find.text('日记'));
      expect(find.text('未命名日记'), findsOneWidget);
    } else {
      await hit(find.widgetWithText(ChoiceChip, '相册'));
      expect(find.text('今天做了一只纸风筝'), findsNothing);
      await hit(find.widgetWithText(ChoiceChip, '日记'));
      expect(find.text('今天做了一只纸风筝'), findsOneWidget);
    }
    await hit(find.byTooltip('更多时光选项'));
    await hit(find.text('分享接收设置'));
    expect(
      find.text(serverRecordsEnabled ? '未命名日记' : '今天做了一只纸风筝'),
      findsOneWidget,
    );
    await hit(find.text('暂停接收'));
    expect(enabled, isFalse);
    expect(find.text('未命名日记'), findsNothing);
    expect(find.text('今天做了一只纸风筝'), findsNothing);
  });
}
