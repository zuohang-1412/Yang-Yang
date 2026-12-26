import 'accounts.dart';

import 'package:crypto/crypto.dart';

import 'package:uuid/uuid.dart';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/child_home.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;
  bool revoked = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure("network");
    final result = await super.send(method, path, body: body, token: token);
    if (revoked && path.endsWith('/managed-children')) return {'items': []};
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('门诊安排、凭证、冷启、换家与撤权', (t) async {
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
      await t.pump(const Duration(milliseconds: 400));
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
      await t.ensureVisible(f.last);
      await t.pumpAndSettle();
      await t.tap(f.last);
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
    const marker = 'clinic-arrangement-session-check';
    if (!cold) {
      await testAccount(repo, const String.fromEnvironment('PHONE'), '虚构小禾');
      await repo.authenticated((api, token) async {
        if ((await api.myGrowth(token)).items.isEmpty) {
          await api.confirmSoloChild(
            ConfirmedChild(
              requestId: const Uuid().v4(),
              nickname: '豆豆',
              parentRole: 'mother',
              guardianConsent: true,
            ),
            token,
          );
        }
      });
    }
    final digest = sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (cold) {
      expect(await vault.read(key: marker), digest);
    } else {
      await vault.write(key: marker, value: digest);
    }
    final owner = (await repo.diaryOwner())!;
    final children = await repo.letterChildren(
      owner,
      IdentityRepository.sessionRevision.value,
    );

    final child = children.singleWhere((c) => c.label.contains('豆豆'));
    Future<void> home() async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: ChildHomePage(repo, owner, records: true)),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<GrowthCard> card() async =>
        (await repo.authenticated((a, t) => a.myGrowth(t))).items.single;
    if (!cold) {
      final initial = await card();
      await repo.authenticated(
        (a, t) => a.recordVaccination(
          VaccinationInput(
            ticket: initial.ticket,
            requestId: const Uuid().v4(),
            project: '虚构疫苗',
            dose: 1,
            given: '2026-01-01',
            clinic: '虚构接种点',
          ),
          t,
        ),
      );
    }
    final before = await card();
    expect(before.entries.where((e) => e.activity == 'vaccine'), hasLength(1));
    Future<void> fill(int i, String v) async {
      await t.enterText(find.byType(TextField).at(i), v);
      await t.pumpAndSettle();
    }

    Future<void> record(
      String state,
      String code, {
      String day = '2026-01-01',
    }) async {
      if (state == '预约') {
        await fill(1, '虚构门诊');
        await fill(2, code);
      } else {
        await hit('沿用凭证 $code');
      }
      await fill(3, day);
      await fill(4, '虚构回电');
      await hit(state);
      await hit('已核实，记录$state');
      await see('$state · $day');
    }

    await home();
    await hit('本人 · 门诊与疫苗安排');
    await see('收藏入口');
    expect(find.textContaining('凭证 甲1'), findsNothing);
    if (!cold) {
      await record('预约', '本人号');
    }
    await see('凭证 本人号');
    await t.pageBack();
    await t.pumpAndSettle();
    await hit(child.label);
    await hit('门诊与疫苗安排');
    await see('核对历史');
    expect(find.textContaining('本人号'), findsNothing);
    if (!cold) {
      await hit('收藏入口');
      await see('★ 北京东城区');
      await hit('北京西城区');
      await see('33968');
      await hit('收藏入口');
      await see('★ 北京西城区');
      await hit('取消收藏');
      await see('收藏入口');
      await fill(0, '虚构市北区');
      await hit('切换地区');
      await see('无预置入口');
      expect(find.text('收藏入口'), findsNothing);
      await record('预约', '外地号');
      await hit('★ 北京东城区');
      await record('预约', '甲1');
      await record('预约', '甲1');
      await see('凭证已登记');
      await record('缺苗', '甲1');
      await record('改期', '甲1', day: '2026-01-02');
      await record('到场', '甲1', day: '2026-01-02');
      await record('预约', '乙2');
      await record('取消', '乙2');
    }
    await see('★ 北京东城区');
    await hit('虚构市北区');
    await see('凭证 外地号');
    await hit('★ 北京东城区');
    expect(find.textContaining('外地号'), findsNothing);
    await see('取消 · 2026-01-01');
    await see('到场 · 2026-01-02');
    await see('缺苗 · 2026-01-01');
    await see('改期 · 2026-01-02');
    expect(find.textContaining('凭证 甲1'), findsNWidgets(4));
    final after = await card();
    expect(
      after.entries.map((e) => e.toJson()),
      before.entries.map((e) => e.toJson()),
    );
    expect(after.clinicRevision, before.clinicRevision);
    link.offline = true;
    await see('未能核验权限');
    expect(find.textContaining('甲1'), findsNothing);
    link.offline = false;
    await hit('未能核验权限，联网重试');
    await see('凭证 甲1');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(find.textContaining('甲1'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await home();
    await hit(child.label);
    await hit('门诊与疫苗安排');
    await see('凭证 甲1');
    link.revoked = true;
    await see('未能核验权限');
    expect(find.textContaining('甲1'), findsNothing);
    if (cold) {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await repo.signOut();
      await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构阿青',
      );
      final other = (await repo.diaryOwner())!;
      expect(other, isNot(owner));
      await t.pumpWidget(
        MaterialApp(home: ChildHomePage(repo, other, records: true)),
      );
      await hit('本人 · 门诊与疫苗安排');
      await see('核对历史');
      expect(find.textContaining('本人号'), findsNothing);
    }
  });
}
