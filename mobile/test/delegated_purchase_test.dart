import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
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
    expect(path, '/v1/expenses/delegated');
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
  const record = PurchaseCommand(
    grantId: 'g',
    requestId: 'r',
    action: 'record',
    authorizationId: 'old',
    monday: '2026-12-28',
    cents: 8000,
  );
  const retry = PurchaseCommand(
    grantId: 'g',
    requestId: 'retry',
    action: 'recover',
  );
  Matcher failure(String code) =>
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', code));
  test('待确认命令隔离账号和交接，不能被新授权覆盖或转投', () async {
    final server = _Server();
    IdentityRepository reopen() => IdentityRepository(ApiClient(server), store);
    await expectLater(reopen().purchase(record), failure('network'));
    await expectLater(
      reopen().purchase(
        const PurchaseCommand(
          grantId: 'g',
          requestId: 'new',
          action: 'record',
          authorizationId: 'other',
          cents: 1,
        ),
      ),
      failure('purchase_pending'),
    );
    await expectLater(
      reopen().purchase(
        const PurchaseCommand(
          grantId: 'another',
          requestId: 'retry',
          action: 'recover',
        ),
      ),
      failure('purchase_unavailable'),
    );
    await store.write(
      key: IdentityRepository.bindingKey,
      value: '${binding}two',
    );
    await expectLater(
      reopen().purchase(retry),
      failure('purchase_unavailable'),
    );
    expect(server.requests, [record.toJson()]);
    await store.write(
      key: IdentityRepository.bindingKey,
      value: '${binding}one',
    );
    server.mode = 'purchase_unavailable';
    await expectLater(
      reopen().purchase(retry),
      failure('purchase_unavailable'),
    );
    await expectLater(
      reopen().purchase(retry),
      failure('purchase_unavailable'),
    );
    expect(server.requests, [record.toJson(), record.toJson()]);
    expect(
      (await store.readAll()).keys.where((k) => k.contains('.purchase.')),
      isEmpty,
    );
  });
  test('换号后迟到余额不回显也不缓存', () async {
    final server = _Server()..mode = 'hold';
    final repo = IdentityRepository(ApiClient(server), store);
    final check = expectLater(
      repo.purchase(
        const PurchaseCommand(grantId: 'g', requestId: 'v', action: 'view'),
      ),
      failure('session_changed'),
    );
    await server.entered.future;
    await store.write(
      key: IdentityRepository.bindingKey,
      value: '${binding}two',
    );
    server.held.complete({
      'monday': '2026-12-28',
      'authorizationId': 'old',
      'revision': 0,
      'replacing': false,
      'remaining': 2000,
      'entries': [],
      'status': 'view',
      'entryId': '',
      'expiresAt': '2027-01-01T00:00:00Z',
    });
    await check;
    expect((await store.readAll()).length, 2);
  });
}
