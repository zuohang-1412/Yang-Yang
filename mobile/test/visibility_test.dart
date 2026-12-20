import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/visibility.dart';

void main() {
  test('实际候选路径排除待确认、停止和已解除伴侣，保存前复核失效', () async {
    var relation = 'pending', outgoing = 'active';
    final api = ApiClient(
      Transport(
        MockClient((request) async {
          if (request.url.path == '/v1/families') {
            return http.Response(
              jsonEncode({
                'items': [
                  {
                    'familyId': '12345678',
                    'name': 'home',
                    'rosterVersion': 1,
                    'children': [],
                    'members': [
                      {
                        'relation': 'me',
                        'profile': {'yangyangId': 'me', 'nickname': 'one'},
                      },
                      if (relation != 'pending')
                        {
                          'relation': relation,
                          'profile': {'yangyangId': 'other', 'nickname': 'two'},
                        },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          expect(request.url.path, '/v1/partnership');
          expect(jsonDecode(request.body)['action'], 'preview');
          return http.Response(
            jsonEncode({
              'outgoing': outgoing,
              'incoming': 'active',
              'rosterVersion': 1,
            }),
            200,
          );
        }),
      ),
    );
    Future<Set<Audience>> load() async =>
        (await recipients(api, 'mock', 'me', null)).keys.toSet();
    expect(await load(), isEmpty);
    relation = 'partner';
    final chosen = await load();
    expect(chosen.single.id, 'other');
    outgoing = 'stopped';
    expect(allowed(chosen, await load(), null), isFalse);
    relation = 'member';
    expect(await load(), isEmpty);
  });

  test('同名按账号隔离，名单变化、跨家和后来加入不扩权', () {
    const a = Audience('A', 1, '1', '禾');
    const b = Audience('A', 1, '2', '禾');
    expect(allowed({a, b}, {a, b}, 'A'), isTrue);
    expect(allowed({a}, {a, b}, 'B'), isFalse);
    expect(allowed({a}, {b}, 'A'), isFalse);
    expect(allowed({a}, {const Audience('A', 2, '1', '禾')}, 'A'), isFalse);
    expect(
      allowed(
        {a, const Audience('B', 1, '2', '禾')},
        {a, const Audience('B', 1, '2', '禾')},
        null,
      ),
      isFalse,
    );
    expect(scopeLabel({}), '仅自己');
    expect(
      scopeLabel({
        'recipients': [a.json],
      }),
      contains('未发送'),
    );
  });
}
