import 'package:flutter/services.dart';

import 'accounts.dart';

import 'package:crypto/crypto.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/health_profiles.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('系统健康按类别核对和冷启隔离', (t) async {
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
    Future<void> hit(String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 120));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.first), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      final chip = find.ancestor(of: f, matching: find.byType(ChoiceChip));
      await t.tap(chip.evaluate().isEmpty ? f.last : chip.last);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
    }

    Future<void> see(String text) async {
      for (
        var i = 0;
        i < 100 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    const cold = bool.fromEnvironment('READ_BACK');
    const marker = 'system-session-check';
    Future<void> open(String uid) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: HealthProfiles(uid, repo, key: UniqueKey()),
        ),
      );
      await t.pumpAndSettle();
    }

    const channel = MethodChannel('yangyang/system-health');
    final real = await channel.invokeMethod<bool>('available');
    debugPrint('native available $real');
    expect(real, isNotNull);
    if (real == true && !cold) {
      try {
        final initial = await channel.invokeListMethod('read', '步数');
        expect(initial, isEmpty);
        debugPrint('native empty');
      } on PlatformException catch (e) {
        debugPrint('native blocked ${e.code}');
      }
    }
    if (!cold &&
        real == true &&
        const bool.fromEnvironment('CHECK_SYSTEM_DIALOG')) {
      debugPrint('native request');
      final ok = await channel.invokeMethod<bool>('authorize', '步数');
      debugPrint('native request completed $ok');
      if (ok == true) {
        expect(await channel.invokeListMethod('read', '步数'), isEmpty);
        debugPrint('native steps empty');
      }
    }
    var available = true;
    var allowed = false, version = 1, calls = 0;
    final time = DateTime.now().millisecondsSinceEpoch;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return available;
      if (call.method == 'canRelease') return !allowed;
      calls++;
      if (call.method == 'authorize') return allowed = call.arguments == '步数';
      if (!allowed || call.arguments != '步数') {
        throw PlatformException(code: 'permission');
      }
      return [
        for (final source in ['甲', '乙'])
          {
            'source': source,
            'category': '步数',
            'time': time,
            'version': source == '甲' ? version : 1,
            'id': 'fixture',
            'value': source == '甲' ? 100 + version : 98,
          },
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<String> digest() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    Future<void> page(String uid) async {
      await open(uid);
      await hit('核对系统健康记录');
      await see('确认本人设备与账号绑定');
    }

    const phone = String.fromEnvironment('PHONE');
    if (cold) {
      expect(await vault.read(key: marker), await digest());
      await page((await repo.diaryOwner())!);
      await hit('步数');
      await see('102.0 步');
      expect(calls, 0);
      await repo.signOut();
      await t.pumpAndSettle();
      final other = await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构小林',
      );
      await page(other.profile.yangyangId);
      await hit('步数');
      expect(find.textContaining('102.0'), findsNothing);
      await hit('确认本人设备与账号绑定');
      await see('已绑定其他账号');
      expect(calls, 0);
      return;
    }
    final first = await testAccount(repo, phone, '虚构小禾');
    final uid = first.profile.yangyangId;
    final rev = IdentityRepository.sessionRevision.value;
    final before = await repo.systemSamples(uid, rev, () => true);
    if (before != '[]') {
      // A repeat run may encounter this isolated fixture's previous samples.
      expect(before, contains('fixture'));
      await repo.systemSamples(
        uid,
        rev,
        () => true,
        expected: before,
        next: '[]',
      );
    }
    available = false;
    await open(uid);
    await hit('核对系统健康记录');
    await see('系统健康不可用');
    expect(find.text('核对手记'), findsOneWidget);
    available = true;
    await page(uid);
    expect(calls, 0);
    await hit('确认本人设备与账号绑定');
    await see('已确认本人设备');
    await hit('解除本机关联');
    await hit('确认解除本机关联');
    await see('已解除本机关联');
    await hit('确认本人设备与账号绑定');
    await see('已确认本人设备');
    await hit('申请读取体重');
    await see('未完成授权');
    await t.enterText(find.byType(TextField).last, '63');
    await hit('核对手记');
    await see('待核对');
    await hit('确认保存');
    await see('已保存在本机');
    await hit('步数');
    await hit('申请读取步数');
    await see('请点读取');
    await hit('解除本机关联');
    await hit('确认解除本机关联');
    await see('无法确认全部撤权');
    await hit('读取步数');
    await see('待核对 2');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await see('页面已锁定');
    expect(find.textContaining('101.0 步'), findsNothing);
    await page(uid);
    await hit('确认本人设备与账号绑定');
    await see('已确认本人设备');
    await hit('步数');
    await hit('读取步数');
    await see('待核对 2');
    allowed = false;
    await hit('确认保存');
    await see('无法核对');
    allowed = true;
    await hit('读取步数');
    await see('待核对 2');
    await hit('确认保存');
    await see('时间相近');
    await hit('确认是不同记录并保存');
    await see('已保存在本机');
    await hit('读取步数');
    await see('没有新增');
    version++;
    await hit('读取步数');
    await see('更新将替换');
    await hit('确认是不同记录并保存');
    await see('已保存在本机');
    expect(find.textContaining('101.0 步'), findsNothing);
    await vault.write(key: marker, value: await digest());
    expect(await vault.read(key: marker), await digest());
    await Future<void>.delayed(const Duration(seconds: 2));
  });
}
