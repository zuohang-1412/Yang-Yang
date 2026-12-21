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
import 'package:yangyang/features/startup/presentation/startup_screen.dart';

void main() {
  Future<void> start(
    WidgetTester t, {
    Future<Response> Function(Request)? onRequest,
    bool simple = false,
  }) async {
    FlutterSecureStorage.setMockInitialValues({
      if (simple) 'yangyang.device.display.v1': '14',
      if (onRequest != null) ...{
        IdentityRepository.sessionKey: 'fixture',
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode("fixture"))}:YY0000000001',
      },
    });
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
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

  testWidgets('简明首页在大字下直达日记、待办和纪念日', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await start(
      t,
      simple: true,
      onRequest: (_) async =>
          Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200),
    );
    await t.pumpAndSettle();
    expect(find.text('简明首页'), findsOneWidget);
    expect(find.text('最近时光'), findsNothing);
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
