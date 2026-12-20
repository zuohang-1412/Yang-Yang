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
  for (final expired in [false, true]) {
    testWidgets('切换后旧查询与恢复请求迟到，旧会话失效=$expired', (t) async {
      FlutterSecureStorage.setMockInitialValues({});
      final pending = Completer<http.Response>();
      var waiting = false;
      var count = 0;
      final client = MockClient((r) async {
        if (r.url.path != '/v1/me') return http.Response('{"items":[]}', 200);
        if (r.headers['Authorization'] == 'Bearer B') {
          return http.Response('{"yangyangId":"B","nickname":"New"}', 200);
        }
        if (waiting) {
          count++;
          return pending.future;
        }
        return http.Response('{"yangyangId":"A","nickname":"Old"}', 200);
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

      await login('A');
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
      await tap('查询当前对象');
      await tap('选为待办对象');
      expect(find.textContaining('待办对象：Old'), findsOneWidget);
      waiting = true;
      final restore = repo.restore();
      await tap('查询当前对象');
      expect(count, 2);
      await login('B');
      pending.complete(
        expired
            ? http.Response('{"code":"sign_in_required"}', 401)
            : http.Response('{"yangyangId":"A","nickname":"Old"}', 200),
      );
      await t.pumpAndSettle();
      expect(await restore, isNull);
      expect(find.textContaining('账号已切换'), findsOneWidget);
      expect(find.textContaining('Old'), findsNothing);
      expect(find.textContaining('待办对象：'), findsNothing);
      expect((await repo.restore())?.yangyangId, 'B');
      await t.pageBack();
      await t.pumpAndSettle();
      await tap('我的助手');
      expect(find.textContaining('登录人：New'), findsOneWidget);
    });
  }
}
