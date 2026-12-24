import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/chat_vault.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = FlutterSecureStorage();
  test('迁出断网、丢回执、重复提交与重建仓库，换号和撤权均不能交付', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const me = 'YY0000000001';
    final entry = ExitEntry(
      item: 'cloud-1',
      kind: '隔离样本',
      checksum: sha256.convert(utf8.encode('abc')).toString(),
      size: 3,
    );
    final plan = ExitBatch(
      owner: me,
      stamp: 'current',
      entries: [entry],
      body: 'abc',
    );
    var calls = 0, revoked = false;
    final client = MockClient((r) async {
      calls++;
      if (revoked) return http.Response('{"code":"exit_changed"}', 409);
      if (calls == 1) throw http.ClientException('offline');
      if (calls == 2) throw TimeoutException('lost');
      return http.Response.bytes(utf8.encode(jsonEncode(plan.toJson())), 200);
    });
    addTearDown(client.close);
    IdentityRepository open() =>
        IdentityRepository(ApiClient(Transport(client)), store);
    final repo = open();
    Future<void> login(String id) async {
      await repo.saveSession(
        SignIn(
          token: id,
          profile: Profile(yangyangId: id, nickname: '禾'),
          created: false,
        ),
      );
    }

    await login(me);
    final revision = IdentityRepository.sessionRevision.value;
    Future<String> read() => open().exitPart(plan, 'personal', entry, revision);
    for (var i = 0; i < 2; i++) {
      await expectLater(read(), throwsA(isA<ApiFailure>()));
    }
    expect(await read(), 'abc');
    expect(await read(), 'abc');
    expect(calls, 4);
    revoked = true;
    await expectLater(read(), throwsA(isA<ApiFailure>()));
    await expectLater(
      repo.exitBatch(me, revision, 'personal', stamp: plan.stamp),
      throwsA(isA<ApiFailure>()),
    );
    await login('YY0000000002');
    await expectLater(read(), throwsA(isA<ApiFailure>()));
    expect(calls, 6);
  });
  test('降级清单只计读回成功的副本，换号隔离，损坏时重新导出', () async {
    FlutterSecureStorage.setMockInitialValues({});
    var calls = 0;
    final httpClient = MockClient((r) async {
      calls++;
      return http.Response(
        jsonEncode({'content': calls == 1 ? 'wrong' : 'abc'}),
        200,
      );
    });
    addTearDown(httpClient.close);
    final repo = IdentityRepository(ApiClient(Transport(httpClient)), store);
    Future<void> login(String owner) async {
      await repo.saveSession(
        SignIn(
          token: owner,
          profile: Profile(yangyangId: owner, nickname: '禾'),
          created: false,
        ),
      );
    }

    const me = 'YY0000000001';
    await login(me);
    final risk = MigrationView(
      owner: me,
      version: 'a',
      deadline: '',
      days: 0,
      excess: 0,
      alerts: [],
      notices: [],
      ready: false,
      restorable: false,
      files: [
        RiskFile(
          sample: 1,
          size: 3,
          held: true,
          checksum: sha256.convert(utf8.encode('abc')).toString(),
        ),
      ],
    );
    final counts = <int>[];
    Future<void> check(bool download) => repo.exportRisk(
      risk,
      IdentityRepository.sessionRevision.value,
      counts.add,
      download: download,
    );
    await expectLater(check(true), throwsStateError);
    expect(counts, isEmpty);
    await check(true);
    await check(true);
    expect(calls, 2);
    expect(counts, [1, 1]);
    await login('YY0000000002');
    await expectLater(check(true), throwsA(isA<ApiFailure>()));
    expect(await repo.exitCopies(), isEmpty);
    await login(me);
    final key = (await store.readAll()).keys.singleWhere(
      (k) => k.contains('.exit.'),
    );
    await store.write(key: key, value: 'damaged');
    await check(false);
    expect(counts, [1, 1]);
    await check(true);
    expect(counts, [1, 1, 1]);
    expect(calls, 3);
    expect((await repo.exitCopies()).values.single, 'abc');
  });

  test('退家迁移核对内容、换号与损坏，不联网读取副本', () async {
    FlutterSecureStorage.setMockInitialValues({});
    var calls = 0;
    final client = MockClient((request) async {
      expect(request.url.path, '/v1/me/quota/export');
      calls++;
      return http.Response(
        jsonEncode({'content': calls == 1 ? 'wrong' : 'fixture'}),
        200,
      );
    });
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    Future<void> login(String id) async {
      await repo.saveSession(
        SignIn(
          token: id,
          profile: Profile(yangyangId: id, nickname: '禾'),
          created: false,
        ),
      );
    }

    await login('YY0000000001');
    final plan = ExitPlan(
      owner: 'YY0000000001',
      files: [
        StoredSample(
          sample: 77,
          checksum: sha256.convert(utf8.encode('fixture')).toString(),
        ),
      ],
      used: 7,
      before: 7000,
      after: 5000,
      stamp: 'preview',
      handover: false,
    );
    Future<int> migrate() =>
        repo.migrateForExit(plan, IdentityRepository.sessionRevision.value);
    await expectLater(migrate(), throwsStateError);
    expect(await repo.exitCopies(), isEmpty);
    expect(await migrate(), greaterThan(0));
    expect((await repo.exitCopies()).values.single, 'fixture');
    await login('YY0000000002');
    expect(await repo.exitCopies(), isEmpty);
    await expectLater(migrate(), throwsA(isA<ApiFailure>()));
    await login('YY0000000001');
    final key = (await store.readAll()).keys.singleWhere(
      (k) => k.contains('.exit.'),
    );
    await store.write(key: key, value: 'damaged');
    await expectLater(repo.exitCopies(), throwsStateError);
    expect(calls, 2);
  });

  test('原件选择仅随账号保存在本机，无会话不分配', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final client = MockClient((_) async => fail('无需联网'));
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    Future<void> login(String id) async {
      await repo.saveSession(
        SignIn(
          token: id,
          profile: Profile(yangyangId: id, nickname: '禾'),
          created: false,
        ),
      );
    }

    expect(await repo.personalQuota(ownDevice: true), isNull);
    await login('YY0000000001');

    await repo.personalQuota(ownDevice: true);
    await login('YY0000000002');
    expect((await repo.personalQuota())!.ownDevice, isFalse);
    await login('YY0000000001');
    expect((await repo.personalQuota())!.ownDevice, isTrue);
    expect((await repo.personalQuota(ownDevice: false))!.ownDevice, isFalse);
  });

  for (final lost in [false, true]) {
    test('注销回执丢失=$lost，换号后不返回旧回执或删除新身份', () async {
      final oldSlot = ChatVault.slot('YY0000000001', silicon);
      final newSlot = ChatVault.slot('YY0000000002', silicon);
      FlutterSecureStorage.setMockInitialValues({
        IdentityRepository.sessionKey: 'old',
        IdentityRepository.bindingKey:
            '${sha256.convert(utf8.encode("old"))}:YY0000000001',
        oldSlot: 'fixture-old',
        newSlot: 'fixture-new',
      });
      final sent = Completer<void>();
      final result = Completer<http.Response>();
      final client = MockClient((request) async {
        sent.complete();
        return result.future;
      });
      addTearDown(client.close);
      final repo = IdentityRepository(ApiClient(Transport(client)), store);
      final pending = repo.decideClosure(
        const Decision(ticket: 'test', confirmed: true),
      );
      await sent.future;
      await repo.saveSession(
        const SignIn(
          token: 'new',
          profile: Profile(yangyangId: 'YY0000000002', nickname: 'B'),
          created: false,
        ),
      );
      if (lost) {
        result.completeError(http.ClientException('offline'));
      } else {
        result.complete(
          http.Response('{"submitted":true,"report":"old"}', 200),
        );
      }
      await expectLater(pending, throwsA(isA<ApiFailure>()));
      expect(await repo.diaryOwner(), 'YY0000000002');
      expect(await store.read(key: oldSlot), isNull);
      expect(await store.read(key: newSlot), 'fixture-new');
    });
  }

  test('旧版短信会话不能恢复登录或解锁离线日记', () async {
    FlutterSecureStorage.setMockInitialValues({
      'yangyang.development.session': 'obsolete',
      'yangyang.development.diaryOwner':
          '${sha256.convert(utf8.encode("obsolete"))}:YY0000000001',
    });
    final client = MockClient((_) async => fail('不应发送旧令牌'));
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    expect(await repo.restore(), isNull);
    expect(await repo.diaryOwner(), isNull);
  });

  test('服务断开或返回空会话时不保存身份', () async {
    FlutterSecureStorage.setMockInitialValues({});
    var offline = true;
    final client = MockClient((request) async {
      if (offline) throw http.ClientException('offline');
      return http.Response(
        '{"token":"","created":false,"profile":{"nickname":"A","yangyangId":"YY0000000001"}}',
        200,
      );
    });
    addTearDown(client.close);
    final repo = IdentityRepository(ApiClient(Transport(client)), store);
    for (final error in ['network', 'service_error']) {
      await expectLater(
        repo.login('13900000001', 'fictional-test'),
        throwsA(isA<ApiFailure>().having((e) => e.code, 'code', error)),
      );
      expect(await store.readAll(), isEmpty);
      offline = false;
    }
  });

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
          expect(request.url.path, '/v1/sessions');
          expect(auth, isNull);
          expect(body['phone'], '13900000001');
          expect(body['password'], 'wrong-password');
          expect(body.containsKey('nickname'), isFalse);
          return http.Response('{"code":"invalid_login"}', 401);
        case 2:
          expect(request.url.path, '/v1/registrations');
          expect(body['phone'], '13900000001');
          expect(body['password'], ' 密码不应去除首尾空格 ');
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
    await expectLater(
      repo.login('13900000001', 'wrong-password'),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'invalid_login')),
    );
    expect(await store.readAll(), isEmpty);
    final result = await repo.register('13900000001', ' 密码不应去除首尾空格 ', ' 小禾 ');
    expect(result.profile.nickname, '小禾');
    expect(result.created, isTrue);
    expect(
      (await store.readAll()).keys,
      unorderedEquals([
        IdentityRepository.sessionKey,
        IdentityRepository.bindingKey,
      ]),
    );
    expect(await store.read(key: IdentityRepository.sessionKey), 'session');
    expect(await repo.diaryOwner(), 'YY0000000001');
    await expectLater(
      repo.restore(),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'network')),
    );
    expect(
      (await store.readAll()).keys,
      unorderedEquals([
        IdentityRepository.sessionKey,
        IdentityRepository.bindingKey,
      ]),
    );
    expect(await store.read(key: IdentityRepository.sessionKey), 'session');
    expect(await repo.diaryOwner(), 'YY0000000001');
    expect(await repo.restore(), isNull);
    expect(await store.readAll(), isEmpty);
    expect(step, 4);
  });
}
