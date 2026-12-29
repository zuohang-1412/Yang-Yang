import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:go_router/go_router.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

Future<void> tapText(WidgetTester tester, String text) async {
  final element = find.text(text);
  await tester.ensureVisible(element);
  await tester.pumpAndSettle();
  await tester.tap(element);
  await tester.pumpAndSettle();
}

Future<void> openFamily(
  WidgetTester tester,
  Future<Response> Function(Request) handler, {
  String entry = '家人',
  List<Map<String, String>> spaces = const [],
}) async {
  FlutterSecureStorage.setMockInitialValues({
    IdentityRepository.sessionKey: 'demo',
  });
  var overview = true;
  var readingInvites = false;
  final client = MockClient((request) async {
    if (request.method == 'GET' && request.url.path == '/v1/spaces') {
      return Response.bytes(utf8.encode(jsonEncode({'items': spaces})), 200);
    }
    // 首页恢复时独立核对分龄，不消耗家庭子页面的模拟响应。
    if (request.method == 'GET' &&
        request.url.path == '/v1/bindings/age-mode') {
      return Response('{"code":"trusted_device_required"}', 409);
    }
    if (request.method == 'GET' &&
        request.url.path == '/v1/partner-invitations' &&
        (overview || entry != '家人')) {
      return Response('{"items":[],"history":[]}', 200);
    }
    // 邀请页读取家庭概览，子页面也会独立查询家庭，后者交给用例核对。
    if (request.method == 'GET' && entry != '家人') {
      if (request.url.path == '/v1/elder-invitations') readingInvites = true;
      if (readingInvites &&
          const {
            '/v1/families',
            '/v1/elder-invitations',
            '/v1/elder-families',
          }.contains(request.url.path)) {
        if (request.url.path == '/v1/elder-families') readingInvites = false;
        return Response('{"items":[]}', 200);
      }
    }
    return handler(request);
  });
  addTearDown(client.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        identityProvider.overrideWith(
          (ref) => IdentityRepository(
            ApiClient(Transport(client)),
            const FlutterSecureStorage(),
          ),
        ),
      ],
      child: const YangYangApp(),
    ),
  );
  await tester.pumpAndSettle();
  overview = false;
  await tapText(tester, '家人');
  if (entry == '亲子邀请') {
    await tapText(tester, '邀请');
  } else if (entry == '照护权限') {
    // Exercise the existing grant, handoff and offline flows directly.
    await openCareForTest(tester);
    return;
  } else if (entry == '孩子的档案') {
    await tapText(tester, '更多服务');
  }
  if (entry != '家人') await tapText(tester, entry);
}

Future<void> openCareForTest(WidgetTester tester) async {
  GoRouter.of(tester.element(find.text('家人').last)).push('/care');
  await tester.pumpAndSettle();
}
