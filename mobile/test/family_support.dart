import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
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
  String entry = '小家与邀请',
}) async {
  FlutterSecureStorage.setMockInitialValues({
    'yangyang.development.session': 'demo',
  });
  final client = MockClient(handler);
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
  await tapText(tester, '进入秧秧');
  await tapText(tester, entry);
}
