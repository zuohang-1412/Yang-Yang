import "package:yangyang/features/knowledge.dart";

import 'dart:convert';

import 'package:uuid/uuid.dart';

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

class Audit extends Transport {
  String mode = '';
  final requests = <String>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) {
    if (path.startsWith('/v1/knowledge')) {
      requests.add('$method $path ${jsonEncode(body)} ${token == null}');
      if (mode == 'offline') throw const ApiFailure('network');
      if (mode == 'unknown') {
        return Future.value({
          'edition': indexEdition,
          'source': '',
          'status': 'active',
        });
      }
      if (mode == 'withdrawn') {
        return Future.value({
          'edition': indexEdition,
          'source': indexUrl,
          'status': 'withdrawn',
        });
      }
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('目录失效、隐私和冷启', (t) async {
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
    final link = Audit();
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
    const marker = 'index-session-check';
    Future<void> open(String uid) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: HealthProfiles(uid, repo, key: UniqueKey()),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<String> digest() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    final uid = cold
        ? (await repo.diaryOwner())!
        : (await testAccount(
            repo,
            const String.fromEnvironment('PHONE'),
            '虚构小禾',
          )).profile.yangyangId;
    if (cold) {
      expect(await vault.read(key: marker), await digest());
    } else {
      await vault.write(key: marker, value: await digest());
      await repo.authenticatedOwner(
        uid,
        (api, token) => api.healthProfile(
          HealthRequest(
            owner: uid,
            category: '体检',
            action: '代记',
            value: '虚构核对单',
            requestId: const Uuid().v4(),
          ),
          token,
        ),
      );
    }
    Future<void> checkRecord() async {
      final result = await repo.authenticatedOwner(
        uid,
        (api, token) => api.healthProfile(
          HealthRequest(owner: uid, category: '体检', action: '查看'),
          token,
        ),
      );
      expect(result.items.single.value, '虚构核对单');
    }

    await checkRecord();
    var clock = DateTime.utc(2027, 1, 25, 23, 59, 58);
    Future<void> page() async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: KnowledgePage(transport: link, clock: () => clock),
        ),
      );
      await t.pumpAndSettle();
    }

    void stopped() => expect(find.textContaining('建议按产品'), findsNothing);
    link.mode = 'offline';
    await page();
    await see('离线或更新校验失败');
    await see(cold ? '上次已核目录' : '资料不可用');
    stopped();
    link.mode = '';
    await hit('重新核对');
    await see('建议按产品');
    clock = DateTime.utc(2027, 1, 26);
    await see('已过期');
    stopped();
    clock = DateTime.utc(2026, 12, 27);
    link.mode = 'unknown';
    await hit('重新核对');
    await see('来源或版本不明');
    stopped();
    link.mode = '';
    await hit('链接失效');
    await see('开发服务已收到纠错');
    if (cold) {
      await hit('重新核对');
      await see('建议按产品');
      link.mode = 'withdrawn';
      await hit('重新核对');
      await see('已撤回');
      stopped();
      link.mode = '';
      await page();
      await see('已撤回');
      stopped();
    }
    expect(
      link.requests,
      contains(
        'POST /v1/knowledge/report {"edition":"US-20261226-1","reason":"链接失效"} true',
      ),
    );
    expect(
      link.requests.where((r) => !r.startsWith('POST ')),
      everyElement('GET /v1/knowledge null true'),
    );
    await open(uid);
    await hit('核对知识来源并纠错');
    await see(cold ? '已撤回' : '目录校验通过');
    await checkRecord();
  });
}
