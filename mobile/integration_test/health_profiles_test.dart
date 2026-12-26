import 'package:uuid/uuid.dart';

import 'dart:io';

import 'package:share_plus/share_plus.dart';
import 'package:yangyang/features/health_export.dart';

import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/health_profiles.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool drop = false;
  bool offline = false, expired = false;
  Future<void> Function()? afterRead;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final response = await super.send(method, path, body: body, token: token);
    if (drop && body?['action'] == '代记') {
      drop = false;
      expect(response['items'], isEmpty);
      throw const ApiFailure('network');
    }
    if (path.endsWith('/health') &&
        ['查看', '导出', '分享'].contains(body?['action']) &&
        afterRead != null) {
      final hook = afterRead!;
      afterRead = null;
      await hook();
    }
    if (expired && path.endsWith('/health')) {
      return {...response, 'until': '2000-01-01T00:00:00Z'};
    }
    return response;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('健康档案逐项核权', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      final chip = find.ancestor(of: f.last, matching: find.byType(ChoiceChip));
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
    const marker = 'health-session-check';
    Future<void> open(String uid) async {
      await t.pumpWidget(
        MaterialApp(home: HealthProfiles(uid, repo, key: UniqueKey())),
      );
      await t.pumpAndSettle();
    }

    Future<void> fill(int index, String text) async {
      final field = find.byType(TextField).at(index);
      await t.ensureVisible(field);
      await t.enterText(field, text);
      await t.pump();
    }

    if (cold) {
      final digest = sha256
          .convert(
            (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
          )
          .toString();
      expect(await vault.read(key: marker), digest);
      link.offline = true;
      await open((await vault.read(key: 'health-test-owner'))!);
      await hit('查看');
      await see('无法核实');
      expect(find.textContaining('001.20'), findsNothing);
      return;
    }
    final first = await testAccount(
      repo,
      const String.fromEnvironment('PHONE'),
      '虚构小禾',
    );
    final me = first.profile.yangyangId;
    final api = ApiClient(link);
    final other = await testSession(
      api,
      const String.fromEnvironment('SECOND_PHONE'),
      '虚构小林',
    );
    final uid = other.profile.yangyangId;
    await open(me);
    for (final cat in ['血压', '血糖', '心率', '过敏', '视力', '体检', '慢病']) {
      await hit(cat);
      await see('当前档案 · $me · $cat');
      await fill(1, '001.20');
      await fill(2, '原单位');
      await hit('保存手记');
      await see('手记已保存');
      await hit('查看');
      await see('001.20 原单位');
      await see('手记 · $me');
    }
    File? sent;
    final deliveries = <String>[];
    healthDelivery = (params) async {
      if (params.files != null) {
        sent = File(params.files!.single.path);
        deliveries.add(await sent!.readAsString());
      } else {
        deliveries.add(params.text!);
      }
      return const ShareResult('', ShareResultStatus.dismissed);
    };
    addTearDown(() => healthDelivery = null);
    await hit('导出');
    await see('JSON 文件预览');
    await hit('确认导出');
    await see('已取消导出');
    expect(await sent!.exists(), isFalse);
    await hit('分享');
    await see('分享文字预览');
    await hit('确认分享');
    await see('已取消分享');
    expect(deliveries, hasLength(2));
    expect(deliveries.first, deliveries.last);
    expect(deliveries.first, contains('001.20'));
    expect(deliveries.first, isNot(contains(me)));
    await fill(3, uid);
    await hit('授予或调整');
    await see('已更新授权');
    await hit('撤回所选权限');
    await see('已撤回');
    Future<HealthResult> remote(int m, [String right = '查看']) =>
        api.healthProfile(
          HealthRequest(
            owner: uid,
            category: '慢病',
            action: '授权',
            right: right,
            recipient: me,
            minutes: m,
          ),
          other.token,
        );
    await api.healthProfile(
      HealthRequest(
        owner: uid,
        category: '慢病',
        action: '代记',
        requestId: const Uuid().v4(),
        value: '虚构复核记录',
      ),
      other.token,
    );
    await remote(10);
    await fill(0, uid);
    await remote(10, '代记');
    Future<int> countNotes() async => (await api.healthProfile(
      HealthRequest(owner: uid, category: '慢病', action: '查看'),
      other.token,
    )).items.length;
    final start = await countNotes();
    for (final revoke in [false, true]) {
      await fill(1, '代记丢回执');
      link.drop = true;
      await hit('保存手记');
      await see('无法核实手记结果');
      expect(link.drop, isFalse);
      if (revoke) await remote(0, '代记');
      await hit('保存手记');
      await see(revoke ? '无法核实手记结果' : '手记已保存');
      expect(await countNotes(), start + (revoke ? 2 : 1));
    }
    await fill(1, '');

    await hit('查看');
    await see('虚构复核记录');
    await remote(0);
    await see('无法核实');
    expect(find.textContaining('虚构复核记录'), findsNothing);
    await remote(10);
    link.afterRead = () async {
      await remote(0);
    };
    await hit('查看');
    await see('无法核实');
    expect(link.afterRead, isNull);
    for (final a in ['导出', '分享']) {
      await remote(10, a);
      await hit(a);
      await see('确认$a');
      link.afterRead = () async {
        await remote(0, a);
      };
      await hit('确认$a');
      await see('交接中止');
      expect(deliveries, hasLength(2));
    }
    expect(find.textContaining('虚构复核记录'), findsNothing);
    for (final a in ['导出', '分享']) {
      await remote(10, a);
      await hit(a);
      await see('确认$a');
      link.expired = true;
      await hit('确认$a');
      await see('交接中止');
      link.expired = false;
      final before = deliveries.length;
      await hit(a);
      await see('确认$a');
      await api.healthProfile(
        HealthRequest(
          owner: uid,
          category: '慢病',
          action: '代记',
          requestId: const Uuid().v4(),
          value: '新增手记',
        ),
        other.token,
      );
      await hit('确认$a');
      await see('交接中止');
      expect(deliveries, hasLength(before));
      await hit(a);
      await see('确认$a');
      await hit('确认$a');
      await see('已取消$a');
      expect(deliveries, hasLength(before + 1));
      expect(deliveries.last, isNot(contains(uid)));
      await remote(0, a);
    }
    await remote(10);
    await hit('查看');
    await see('虚构复核记录');
    IdentityRepository.receiptScope.value++;
    await t.pump();
    await see('档案已锁定');
    await open(me);
    await hit('查看');
    await see('001.20 原单位');
    await repo.saveSession(other);
    await t.pump();
    await see('档案已锁定');
    await vault.write(key: 'health-test-owner', value: uid);
    await vault.write(
      key: marker,
      value: sha256
          .convert(
            (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
          )
          .toString(),
    );
    expect(await vault.read(key: marker), isNotNull);
    await Future<void>.delayed(const Duration(seconds: 2));
  });
}
