import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('独立本地服务联调，注册、退出、密码错误和重新登录', () async {
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    FlutterSecureStorage.setMockInitialValues({});
    const storage = FlutterSecureStorage();
    final transport = Transport();
    addTearDown(transport.close);
    final api = ApiClient(transport);
    final repo = IdentityRepository(api, storage);
    const phone = String.fromEnvironment('YY_PHONE');
    const password = '临时隔离联调-password';
    final first = await repo.register(phone, password, '小禾');
    expect(first.created, isTrue);
    final id = first.profile.yangyangId;
    expect(await repo.diaryOwner(), id);
    expect((await repo.restore())!.yangyangId, id);
    final token = await storage.read(key: IdentityRepository.sessionKey);
    await repo.signOut();
    expect(await storage.readAll(), isEmpty);
    await expectLater(
      api.myProfile(token!),
      throwsA(
        isA<ApiFailure>().having((e) => e.code, 'code', 'sign_in_required'),
      ),
    );
    await expectLater(
      repo.login(phone, 'incorrect-password'),
      throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'invalid_login')),
    );
    expect(await storage.readAll(), isEmpty);
    final second = await repo.login(phone, password);
    expect(second.created, isFalse);
    expect(second.profile.yangyangId, id);
    expect((await storage.readAll()).values, isNot(contains(password)));
    await repo.signOut();
  });
}
