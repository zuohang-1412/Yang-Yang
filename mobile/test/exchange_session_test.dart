import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/ledger.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Server extends Fake implements Transport {
  final requests = <Map<String, dynamic>>[];
  final held = Completer<Map<String, dynamic>>();
  final entered = Completer<void>();
  String mode = 'network';
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    expect(path, '/v1/expenses/gift-exchange');
    requests.add(body!);
    if (mode == 'hold') {
      entered.complete();
      return held.future;
    }
    throw ApiFailure(mode);
  }
}

void main() {
  const store = FlutterSecureStorage();
  final binding = '${sha256.convert(utf8.encode("token"))}:';
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'token',
      IdentityRepository.bindingKey: '${binding}one',
    });
  });
  Matcher failure(String code) =>
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', code));
  test('换号后迟到备注不回显也不缓存', () async {
    final server = _Server()..mode = 'hold';
    final repo = IdentityRepository(ApiClient(server), store);
    final check = expectLater(
      repo.authenticatedOwner(
        "one",
        (api, t) => api.giftExchange(
          const ExchangeCommand(grantId: 'g', action: 'view'),
          t,
        ),
      ),
      failure('session_changed'),
    );
    await server.entered.future;
    await store.write(
      key: IdentityRepository.bindingKey,
      value: '${binding}two',
    );
    server.held.complete({
      'books': [],
      'notes': [
        {'person': '小林', 'occasion': '婚礼', 'note': '私密'},
      ],
      'revision': 0,
      'permissions': [],
      'expiresAt': '2027-01-01T00:00:00Z',
    });
    await check;
    expect((await store.readAll()).length, 2);
  });

  test('同进程并发提交与重建仓库重试只入账一次', () async {
    final repo = IdentityRepository(ApiClient(_Server()), store);
    await repo.ledger(
      'one',
      Posting('s', '本', '卡', '支出', 100, 20200101, ['', '', '', ''], ''),
    );
    await repo.ledger(
      'one',
      Posting('g', '本', '卡', '礼金关联', 0, 20200101, ['甲', '林', '婚礼', '同学'], 's'),
    );
    final receipt = Posting('r', '本', '卡', '收到回礼', 50, 20200102, [], 's');
    await Future.wait([
      repo.ledger('one', receipt),
      repo.ledger('one', receipt),
    ]);
    final next = IdentityRepository(ApiClient(_Server()), store);
    expect((await next.ledger('one', receipt)).balance('本', '卡'), -50);
    await expectLater(next.ledger('two'), throwsA(isA<ApiFailure>()));
  });
}
