import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';

import 'family_support.dart';

void main() {
  testWidgets('输入配对码只提交本人，核对伴侣后仍须等待正式邀请', (t) async {
    var claims = 0;
    await openFamily(t, (r) async {
      Response ok(Object data) =>
          Response.bytes(utf8.encode(jsonEncode(data)), 200);
      switch (r.url.path) {
        case '/v1/me':
          return ok({'nickname': '小禾', 'yangyangId': 'YY0000000001'});
        case '/v1/face-code':
          final body = jsonDecode(r.body);
          expect(body['code'], 'ABCDEF2345');
          expect(body['action'], 'claim');
          claims++;
          return ok({
            'code': '',
            'peer': [
              {'nickname': '阿远', 'yangyangId': 'YY0000000002'},
            ],
          });
        default:
          return ok({'items': [], 'history': []});
      }
    });
    await tapText(t, '扫码或输入邀请码');
    for (final input in ['123', 'abcdef2345']) {
      await tapText(t, '输入配对码');
      await t.enterText(find.byType(TextField).last, input);
      await tapText(t, '提交账号');
      if (input == '123') expect(claims, 0);
    }
    expect(claims, 1);
    expect(find.text('伴侣 · 阿远 · YY0000000002'), findsOneWidget);
    expect(find.textContaining('已提交账号'), findsOneWidget);
  });
}
