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

void main() {
  testWidgets('只按完整 ID 核对，对方信息和新建意图经确认才发送', (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.development.session': 'demo',
    });
    var lookups = 0;
    var sends = 0;
    final client = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer demo');
      switch (request.url.path) {
        case '/v1/me':
          return Response('{"nickname":"A","yangyangId":"YY0000000001"}', 200);
        case '/v1/partner-candidates':
          lookups++;
          return Response('{"nickname":"B","yangyangId":"YY0000000002"}', 200);
        case '/v1/partner-invitations':
          if (request.method == 'GET') return Response('{"items":[]}', 200);
          sends++;
          expect(request.body, contains('"intent":"new_family"'));
          expect(request.body, contains('"yangyangId":"YY0000000002"'));
          return Response(
            '{"invitationId":"abc","partner":{"nickname":"B","yangyangId":"YY0000000002"},"direction":"sent","status":"pending","intent":"new_family"}',
            200,
          );
        default:
          throw StateError('unexpected request');
      }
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
    Future<void> tap(String text) async {
      final element = find.text(text);
      await tester.ensureVisible(element);
      await tester.tap(element);
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tap('进入秧秧');
    await tap('伴侣邀请');
    await tester.enterText(find.byType(TextField), 'YY000');
    await tap('核对身份');
    expect(lookups, 0);
    await tester.enterText(find.byType(TextField), 'YY0000000002');
    await tap('核对身份');
    expect(lookups, 1);
    expect(sends, 0);
    expect(find.text('B'), findsOneWidget);
    expect(find.textContaining('新建'), findsWidgets);
    await tap('取消');
    expect(sends, 0);
    await tap('核对身份');
    await tap('确认发送');
    expect(sends, 1);
    expect(find.text('等待对方确认'), findsOneWidget);
  });
}
