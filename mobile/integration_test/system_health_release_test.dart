import 'package:flutter/foundation.dart' show debugPrint;

import 'dart:io';

import 'package:flutter/services.dart';

import 'accounts.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('撤权后原账号核验解除，换号不移交历史', (t) async {
    expect(
      const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'),
      isTrue,
      reason: '仅在新建空白模拟器和独立回环服务中运行',
    );
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = Transport();
    addTearDown(link.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(link), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    final repo = c.read(identityProvider);

    // Run after both passes of system_health_test on the same isolated install.
    const channel = MethodChannel('yangyang/system-health');
    final canRelease = await channel.invokeMethod<bool>('canRelease');
    expect(canRelease, Platform.isAndroid);
    debugPrint('native canRelease $canRelease');
    await repo.signOut();
    final original = await testAccount(
      repo,
      const String.fromEnvironment('PHONE'),
      '虚构小禾',
    );
    final uid = original.profile.yangyangId;
    final rev = IdentityRepository.sessionRevision.value;
    final before = await repo.systemSamples(uid, rev, () => true, bind: true);
    expect(before, contains('fixture'));
    final release = repo.systemSamples(uid, rev, () => true, release: true);
    if (Platform.isIOS) {
      await expectLater(
        release,
        throwsA(
          isA<ApiFailure>().having((e) => e.code, 'code', 'still_authorized'),
        ),
      );
      expect(
        await repo.systemSamples(uid, rev, () => true, bind: true),
        before,
      );
      return;
    }
    expect(await release, before);
    await repo.signOut();
    final other = await testAccount(
      repo,
      const String.fromEnvironment('SECOND_PHONE'),
      '虚构小林',
    );
    final second = other.profile.yangyangId;
    final next = IdentityRepository.sessionRevision.value;
    expect(
      await repo.systemSamples(second, next, () => true, bind: true),
      '[]',
    );
    await expectLater(
      channel.invokeListMethod('read', '步数'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'permission'),
      ),
    );
    await repo.systemSamples(second, next, () => true, release: true);
    await repo.signOut();
    await repo.login(const String.fromEnvironment('PHONE'), testPassword);
    expect(
      await repo.systemSamples(
        uid,
        IdentityRepository.sessionRevision.value,
        () => true,
        bind: true,
      ),
      before,
    );
    await Future<void>.delayed(const Duration(seconds: 2));
  });
}
