import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/children/presentation/binding_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/identity/presentation/account_screen.dart';

import 'family_support.dart';

void main() {
  testWidgets('豆豆核对档案并自行设密，密码不一致时不兑换', (t) async {
    var accepted = false;
    final client = MockClient((r) async {
      final data = jsonDecode(utf8.decode(r.bodyBytes));
      if (r.url.path.endsWith('/preview')) {
        expect(data['nickname'], '豆豆');
      } else {
        expect(r.url.path, '/v1/bindings/accept');
        expect(data['ref'], 'demo');
        expect(data['phone'], '');
        expect(data['password'], 'fictional-054');
        accepted = true;
      }
      return Response.bytes(
        utf8.encode(
          jsonEncode({
            'ref': 'demo',
            'name': '豆豆',
            'target': accepted ? 'YY0000000054' : '',
          }),
        ),
        200,
      );
    });
    addTearDown(client.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWith(
            (ref) => IdentityRepository(
              ApiClient(Transport(client)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: const MaterialApp(home: BindingScreen(child: true)),
      ),
    );
    Future<void> fill(String label, String value) async {
      final f = find.byKey(ValueKey(label));
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    await fill('一次性开通码', 'fictional-code-054');
    await fill('档案昵称', '豆豆');
    await tapText(t, '核对原档案');
    await fill('设置密码（至少 10 位）', 'fictional-054');
    await fill('再次输入密码', 'different');
    await tapText(t, '同意绑定并设置密码');
    expect(accepted, isFalse);
    await fill('再次输入密码', 'fictional-054');
    await tapText(t, '同意绑定并设置密码');
    expect(accepted, isTrue);
    expect(find.text('登录原档案'), findsOneWidget);
  });

  testWidgets('补绑遇已有账号，先提示复核，换号清空原凭据', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'demo',
    });
    final client = MockClient((r) async {
      expect(r.url.path, '/v1/bindings/phone');
      expect(jsonDecode(r.body), {
        'phone': '13900005555',
        'password': 'fictional-055',
      });
      return Response('{"code":"phone_review"}', 409);
    });
    addTearDown(client.close);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          identityProvider.overrideWith(
            (ref) => IdentityRepository(
              ApiClient(Transport(client)),
              const FlutterSecureStorage(),
            ),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: ChildPhoneForm())),
        ),
      ),
    );
    await tapText(t, '儿童账号补绑手机号');
    await t.enterText(find.byType(TextField).first, '13900005555');
    await t.enterText(find.byType(TextField).last, 'fictional-055');
    await tapText(t, '验证并补绑');
    expect(find.textContaining('请先核对原账号'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '13900005556');
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    expect(find.textContaining('请先核对原账号'), findsNothing);
  });
}
