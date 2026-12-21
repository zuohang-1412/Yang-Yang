import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/assistant.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  testWidgets('同家庭同人数仅名单版本变化也要拒绝确认', (t) async {
    FlutterSecureStorage.setMockInitialValues({});
    var version = 1;
    var reads = 0;
    final client = MockClient((r) async {
      expect(r.method, 'GET');
      if (r.url.path == '/v1/me') {
        return http.Response(
          '{"yangyangId":"YY0000000002","nickname":"Old"}',
          200,
        );
      }
      reads++;
      return http.Response(
        '{"items":[{"familyId":"F","name":"Home","members":[],"children":[],"rosterVersion":$version}]}',
        200,
      );
    });
    addTearDown(client.close);
    final repo = IdentityRepository(
      ApiClient(Transport(client)),
      const FlutterSecureStorage(),
    );
    await repo.saveSession(
      const SignIn(
        token: 'A',
        profile: Profile(yangyangId: 'YY0000000002', nickname: 'Old'),
        created: false,
      ),
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const MaterialApp(
          home: Scaffold(body: AssistantButton(fromFamily: true)),
        ),
      ),
    );
    Future<void> tap(String s) async {
      final f = find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('我的助手');
    await tap('按操作确认（模拟）');
    await t.enterText(find.byType(TextField).first, 'T01');
    await t.enterText(find.byType(TextField).at(1), '散步');
    await tap('预览本次操作');
    expect(reads, 2);
    version++;
    await tap('本人确认家庭待办');
    expect(reads, 3);
    expect(find.textContaining('核对失败'), findsOneWidget);
    expect(find.textContaining('已确认一次'), findsNothing);
  });
  for (final expired in [false, true]) {
    testWidgets('切换后旧查询与恢复请求迟到，旧会话失效=$expired', (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final pending = Completer<http.Response>();
      final sent = Completer<http.Response>();
      var requested = false;
      var waiting = false;
      var count = 0;
      final requests = <String>[];
      final client = MockClient((r) async {
        requests.add('${r.method} ${r.url.path}');
        if (r.url.path == '/v1/partner-invitations/sent') {
          requested = true;
          return sent.future;
        }
        if (r.url.path != '/v1/me') return http.Response('{"items":[]}', 200);
        if (r.headers['Authorization'] == 'Bearer YY0000000003') {
          return http.Response(
            '{"yangyangId":"YY0000000003","nickname":"New"}',
            200,
          );
        }
        if (waiting) {
          count++;
          return pending.future;
        }
        return http.Response(
          '{"yangyangId":"YY0000000002","nickname":"Old"}',
          200,
        );
      });
      addTearDown(client.close);
      final repo = IdentityRepository(
        ApiClient(Transport(client)),
        const FlutterSecureStorage(),
      );
      Future<void> login(String id) async {
        await repo.saveSession(
          SignIn(
            token: id,
            profile: Profile(yangyangId: id, nickname: id),
            created: false,
          ),
        );
      }

      await login('YY0000000002');
      await t.pumpWidget(
        ProviderScope(
          overrides: [identityProvider.overrideWithValue(repo)],
          child: const MaterialApp(home: Scaffold(body: AssistantButton())),
        ),
      );
      Future<void> tap(String s) async {
        await t.tap(find.text(s));
        await t.pumpAndSettle();
      }

      await tap('我的助手');
      requests.clear();
      const storage = FlutterSecureStorage();
      final before = await storage.readAll();
      await tap('起草本次摘要');
      await tap('查询当前对象');
      expect(requests, ['GET /v1/me', 'GET /v1/me']);
      expect(await storage.readAll(), before);
      await tap('选为待办对象');
      expect(find.textContaining('待办对象：Old'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'YY0000000001');
      await t.ensureVisible(find.text('核对邀请'));
      await tap('核对邀请');
      expect(requested, isTrue);
      await t.ensureVisible(find.text('查询当前对象'));
      waiting = true;
      final restore = repo.restore();
      await tap('查询当前对象');
      expect(count, 2);
      await login('YY0000000003');
      sent.complete(
        http.Response(
          '{"items":[{"partner":{"yangyangId":"YY0000000001","nickname":"Old"},"invitationId":"1","direction":"sent","status":"pending","intent":"new_family","expiresAt":"2099-01-01T00:00:00Z"}]}',
          200,
        ),
      );
      pending.complete(
        expired
            ? http.Response('{"code":"sign_in_required"}', 401)
            : http.Response(
                '{"yangyangId":"YY0000000002","nickname":"Old"}',
                200,
              ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('YY0000000001'), findsNothing);
      expect(find.text('查看待回应邀请'), findsNothing);
      expect(await restore, isNull);
      expect(find.textContaining('账号已切换'), findsOneWidget);
      expect(find.textContaining('Old'), findsNothing);
      expect(find.textContaining('待办对象：'), findsNothing);
      expect((await repo.restore())?.yangyangId, 'YY0000000003');
      await t.pageBack();
      await t.pumpAndSettle();
      await tap('我的助手');
      expect(find.textContaining('登录人：New'), findsOneWidget);
    });
  }
}
