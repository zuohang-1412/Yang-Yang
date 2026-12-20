import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = FlutterSecureStorage();

  test('仅保存设备凭证和离线作者绑定，凭证失效后清除，断网保留重试机会', () async {
    FlutterSecureStorage.setMockInitialValues({});
    var step = 0;
    final client = MockClient((request) async {
      final body = request.bodyBytes.isEmpty
          ? {}
          : jsonDecode(utf8.decode(request.bodyBytes));
      final auth = request.headers['Authorization'];
      expect(request.followRedirects, isFalse);
      switch (++step) {
        case 1:
          expect(request.url.path, '/v1/challenges');
          expect(auth, isNull);
          expect(body, {'phone': '10000000001'});
          return http.Response(
            '{"challengeId":"demo","expiresIn":300,"retryAfter":60,"developmentCode":"123456"}',
            200,
          );
        case 2:
          expect(request.url.path, '/v1/sessions');
          expect(body['challengeId'], 'demo');
          expect(body['code'], '123456');
          expect(body['nickname'], '小禾');
          expect(auth, isNull);
          return http.Response.bytes(
            utf8.encode(
              '{"token":"session","profile":{"yangyangId":"YY0000000001","nickname":"小禾"},"created":true}',
            ),
            200,
          );
        case 3:
          expect(request.url.path, '/v1/me');
          expect(auth, 'Bearer session');
          throw http.ClientException('offline');
        default:
          expect(auth, 'Bearer session');
          return http.Response('{"code":"sign_in_required"}', 401);
      }
    });
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    expect(await repo.restore(), isNull);
    final challenge = await repo.sendCode('10000000001');
    final result = await repo.verify(
      challenge,
      challenge.developmentCode,
      ' 小禾 ',
    );
    expect(result.profile.nickname, '小禾');
    expect(result.created, isTrue);
    expect(
      (await store.readAll()).keys,
      unorderedEquals([
        'yangyang.development.session',
        'yangyang.development.diaryOwner',
      ]),
    );
    expect(await store.read(key: 'yangyang.development.session'), 'session');
    expect(await repo.diaryOwner(), 'YY0000000001');
    await expectLater(
      repo.restore(),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'network')),
    );
    expect(
      (await store.readAll()).keys,
      unorderedEquals([
        'yangyang.development.session',
        'yangyang.development.diaryOwner',
      ]),
    );
    expect(await store.read(key: 'yangyang.development.session'), 'session');
    expect(await repo.diaryOwner(), 'YY0000000001');
    expect(await repo.restore(), isNull);
    expect(await store.readAll(), isEmpty);
    expect(step, 4);
  });
}
