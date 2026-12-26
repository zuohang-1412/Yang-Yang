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
import 'package:yangyang/features/children/presentation/growth_screen.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool revoked = false, secondHome = false;
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/measurements') && drop) {
      drop = false;
      throw const ApiFailure('network');
    }
    if (revoked && path.endsWith('/growth')) return {'items': []};
    if (secondHome && path.endsWith('/growth')) {
      final items = result['items'] as List;
      return {
        'items': [
          ...items,
          {
            ...items.first as Map<String, dynamic>,
            'family': '模拟乙家',
            'home': 'second-home',
            'ticket': 'read-only-fixture',
            'child': '阿果',
            'entries': [],
          },
        ],
      };
    }
    return result;
  }

  bool drop = true;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('身高体重同日实测和重试', (t) async {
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
    const marker = 'measurement-session-check';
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
        final family = (await api.myFamilies(token)).items.single;
        if (family.children.length == 1) {
          await api.confirmFamilyChild(
            ConfirmedFamilyChild(
              familyId: family.familyId,
              rosterVersion: family.rosterVersion,
              requestId: const Uuid().v4(),
              nickname: '小麦',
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
    link.offline = cold;
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: GrowthScreen()),
      ),
    );
    if (cold) {
      await see("无法核对");
      expect(find.textContaining("102.0 cm"), findsNothing);
      link.offline = false;
      await t.tap(find.byIcon(Icons.refresh));
    }
    await see('豆豆');
    await hit('豆豆');
    await see('登记身高体重');
    Future<void> enter(
      String time,
      String cm,
      String kg, {
      String day = '2025-02-01',
      String head = '',
      String note = '',
    }) async {
      await hit('登记身高体重');
      final values = [day, time, cm, kg, head, note];
      for (var i = 0; i < values.length; i++) {
        await t.enterText(find.byType(TextFormField).at(i), values[i]);
      }
      await hit('核对单位');
      await hit('确认记录');
    }

    if (!cold) {
      await hit('登记身高体重');
      await t.enterText(find.byType(TextFormField).at(4), '100.1');
      await hit('核对单位');
      await see('头围最多');
      await hit('取消');
      await enter('07:15', '102.0', '16.25', head: '48.0', note: '会挥手');
      await see('未自动重发');
      link.offline = true;
      await t.tap(find.byIcon(Icons.refresh));
      await see('无法核对');
      link.offline = false;
      await t.tap(find.byIcon(Icons.refresh));
      await see('重试原笔');
      await hit(t.widget<Text>(find.textContaining('重试原笔')).data!);
      await see('已登记测量');
      await enter('19:15', '', '16.300');
      await see('16.300 kg');
      await enter('07:10', '99.0', '', day: '2025-01-01', head: '47.5');
      await enter('07:10', '', '', day: '2025-01-01', note: '自己坐稳');
    }
    await see('体重 未记录');
    await see('16.300 kg');
    await see('102.0 cm');
    final rows = await repo.authenticated((api, t) => api.myGrowth(t));
    expect(rows.items.firstWhere((c) => c.child == '豆豆').entries.length, 4);
    await hit('回看测量变化');
    await see('身高 · 2 个实测点');
    await see('体重 · 2 个实测点');
    await see('头围 · 2 个实测点');
    await see('自己坐稳');
    for (final key in ['cm-0', 'kg-1', 'head-1']) {
      final point = find.byKey(ValueKey(key));
      await t.ensureVisible(point);
      await t.pumpAndSettle();
      await t.tap(point);
      await see('记录人：我');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(
            key == 'head-1'
                ? '48.0 cm'
                : key == 'cm-0'
                ? '99.0 cm'
                : '16.300 kg',
          ),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('来源：虚构出院记录'), findsNothing);
      if (key == 'cm-0') {
        Future<void> fill(String label, String value) async {
          final field = find.byKey(ValueKey(label));
          await t.ensureVisible(field);
          await t.enterText(field, value);
          await t.pumpAndSettle();
        }

        await see('测量日 2025-01-01');
        await fill('出生日期', '2024-02-29');
        await see('实际年龄 10个月3天');
        await hit('已核对早产资料，显示矫正月龄');
        await fill('预产期', '2024-04-01');
        expect(find.textContaining('矫正月龄 9'), findsNothing);
        await fill('资料来源', '虚构出院记录');
        await fill('资料日期', '2024-02-30');
        await see('资料不全');
        await fill('资料日期', '2024-03-01');
        await see('矫正月龄 9个月0天');
        await see('来源：虚构出院记录 · 2024-03-01');
        await hit('关闭矫正月龄');
        expect(find.textContaining('矫正月龄 9'), findsNothing);
        await see('实际年龄 10个月3天');
        await see('测量日 2025-01-01');
      }
      if (key == 'head-1') {
        await hit('女童');
        expect(find.textContaining('P50'), findsNothing);
        await hit('头围 · 软尺量最大枕额周径');
        await t.enterText(find.byType(TextField).last, '61');
        await t.pumpAndSettle();
        expect(find.textContaining('P50'), findsNothing);
        await t.enterText(find.byType(TextField).last, '60');
        await t.pumpAndSettle();
        await see('tab_hcfa_girls_p_0_5.xlsx · 60 月');
        await t.enterText(find.byType(TextField).last, '0');
        await t.pumpAndSettle();
        await see('P50 33.9 cm');
        await see('2026-12-26');
        await see('head-circumference-for-age');
      }
      await hit('关闭');
    }
    await t.drag(find.byType(ListView), const Offset(0, 900));
    await t.pumpAndSettle();
    await hit('小麦');
    await see('小麦 · 代管中');
    await hit('回看测量变化');
    await see('身高 · 暂无实测');
    expect(find.textContaining('99.0 cm'), findsNothing);
    expect(find.byKey(const ValueKey('cm-0')), findsNothing);
    expect(find.textContaining('会挥手'), findsNothing);
    await hit('豆豆');
    await see('会挥手');
    link.secondHome = true;
    await t.tap(find.byIcon(Icons.refresh));
    await see('模拟乙家');
    await hit('模拟乙家 · second');
    await see('阿果 · 代管中');
    expect(find.textContaining('会挥手'), findsNothing);
    final first = rows.items.first;
    await hit(
      '${first.family.split(' · ').first} · ${first.home.substring(0, 6)}',
    );
    await see('豆豆');
    await hit('豆豆');
    await see('会挥手');
    link.revoked = true;
    await t.tap(find.byIcon(Icons.refresh));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    expect(find.textContaining('会挥手'), findsNothing);
    await see('暂无可代记的孩子');
    expect(find.text('豆豆'), findsNothing);
    if (cold) {
      link.revoked = false;
      link.secondHome = false;
      await repo.signOut();
      await testAccount(
        repo,
        const String.fromEnvironment('SECOND_PHONE'),
        '虚构阿青',
      );
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(home: GrowthScreen(key: UniqueKey())),
        ),
      );
      await see('暂无可代记的孩子');
      expect(find.textContaining('会挥手'), findsNothing);
    }
  });
}
