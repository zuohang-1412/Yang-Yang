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

import 'family_support.dart';

void main() {
  testWidgets('家长发起后豆豆绑定本人手机，缺号或密码不一致均不得提交', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'parent',
    });
    var accepted = false;
    var bound = false;
    Response ok(Object body) =>
        Response.bytes(utf8.encode(jsonEncode(body)), 200);
    final client = MockClient((r) async {
      if (r.url.path == '/v1/home-joins') {
        return ok({
          'choices': [
            if (!bound) {'name': '豆豆', 'authorization': 'grant'},
          ],
          'items': [],
        });
      }
      if (r.url.path == '/v1/bindings') {
        expect(r.headers['Authorization'], 'Bearer parent');
        if (r.method == 'GET') {
          return ok({
            'legacy': [],
            'items': [
              if (accepted && !bound)
                {
                  'name': '豆豆',
                  'ref': 'demo',
                  'legacy': false,
                  'target': 'YY0000000054',
                },
            ],
          });
        }
        expect(jsonDecode(r.body)['authorization'], 'grant');
        return ok({'ref': 'demo', 'code': 'fictional-code-054'});
      }
      if (r.url.path.endsWith('/review')) {
        expect(jsonDecode(r.body)['target'], 'YY0000000054');
        bound = true;
        return ok({'status': 'bound'});
      }
      final data = jsonDecode(utf8.decode(r.bodyBytes));
      expect(data['code'], 'fictional-code-054');
      if (r.url.path.endsWith('/preview')) {
        expect(data['nickname'], '豆豆');
      } else {
        expect(r.url.path, '/v1/bindings/accept');
        expect(data['ref'], 'demo');
        expect(data['phone'], '13900000541');
        expect(data['password'], 'fictional-054');
        accepted = true;
      }
      return ok({
        'ref': 'demo',
        'name': '豆豆',
        'legacy': false,
        'target': accepted ? 'YY0000000054' : '',
      });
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
        child: const MaterialApp(home: BindingScreen()),
      ),
    );
    await t.pumpAndSettle();
    await tapText(t, '为 豆豆 绑定本人手机号');
    Future<void> fill(String label, String value) async {
      final f = find.byKey(ValueKey(label));
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    await fill('档案昵称', '豆豆');
    await tapText(t, '核对原档案');
    await fill('设置密码（至少 10 位）', 'fictional-054');
    await fill('再次输入密码', 'fictional-054');
    await tapText(t, '同意绑定并设置密码');
    expect(accepted, isFalse);
    await fill('本人手机号', '13900000541');
    await fill('再次输入密码', 'different');
    await tapText(t, '同意绑定并设置密码');
    expect(accepted, isFalse);
    await fill('再次输入密码', 'fictional-054');
    await tapText(t, '同意绑定并设置密码');
    expect(accepted, isTrue);
    expect(bound, isFalse);
    await tapText(t, '确认绑定 YY0000000054');
    expect(find.text('已绑定，沿用原档案'), findsOneWidget);
    expect(bound, isTrue);
  });
}
