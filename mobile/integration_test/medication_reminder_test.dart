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

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:yangyang/features/medication_alert.dart';

import 'package:yangyang/features/child_home.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool revoked = false, offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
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
  testWidgets('本人及代管用药提醒、复核、冷启、换家与撤权', (t) async {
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
    const marker = 'medication-session-check';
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

    final messages = <MethodCall>[];
    bool grant = false;
    const channel = MedicationAlert.channel;
    void mock(bool enabled) {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        enabled
            ? (call) async {
                messages.add(call);
                return call.method == 'clearLocal' ? null : grant;
              }
            : null,
      );
    }

    if (Platform.isIOS && !cold) {
      expect(await channel.invokeMethod<bool>('authorized'), isFalse);
    }
    mock(true);
    addTearDown(() {
      MedicationAlert.current?.stop();
      mock(false);
    });
    Future<void> input(String name, String times) async {
      await t.enterText(find.byType(TextField).at(0), name);
      await t.enterText(find.byType(TextField).at(1), times);
      await t.pumpAndSettle();
    }

    Future<void> create(String name, String times) async {
      await input(name, times);
      await hit('已核对安排，从今天开始');
      await see('已更新本机提醒');
    }

    await home();
    await hit('本人 · 确认用药');
    await hit('用药提醒与复核');
    if (!cold) {
      await hit('开启前台通知');
      await see('通知未授权');
      await create('虚构甲', '00:00 08:00 21:00');
      await input('虚构甲', '08:00');
      await hit('已核对安排，从今天开始');
      await see('避免重复');
      await hit('跳过这一次');
      await see('21:00 · 虚构甲 · 跳过');
      await hit('取消每日 08:00 提醒');
      await see('08:00 · 虚构甲 · 已取消');
      await hit('返回手记');
      await see('本机历史 · 0 条');
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day);
      String stamp(DateTime value) => value.toString().split('.').first;
      for (final minutes in [-30, -5, 0]) {
        await input(
          minutes == 0 ? '虚构甲' : '虚构乙',
          stamp(midnight.add(Duration(minutes: minutes))),
        );
        await hit('核对用药');
        if (minutes == 0) {
          await see('23:30:00');
          await see('23:55:00');
          await hit('取消');
          await see('本机历史 · 2 条');
          await input('虚构甲', stamp(midnight));
          await hit('核对用药');
        }
        await hit(minutes == -30 ? '确认已用药' : '已核对，另记一次');
        await see('已在本机记录');
      }
      await hit('用药提醒与复核');
      await hit('确认关联 · 本人 · 虚构甲 · ${stamp(midnight)} · 虚构小禾');
    }
    await see('00:00 · 虚构甲 · 已记录');
    await see('21:00 · 虚构甲 · 跳过');
    await see('08:00 · 虚构甲 · 已取消');
    await hit('前一天');
    await see('当天没有安排');
    await hit('今天');
    if (cold) {
      await hit('返回手记');
      final undo = find.text('撤销误记').first;
      await Scrollable.ensureVisible(t.element(undo), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(undo);
      await t.pumpAndSettle();
      await hit('确认撤销');
      await see('已撤销误记');
      await hit('用药提醒与复核');
      await see('00:00 · 虚构甲 · 待确认');
    }
    await hit('返回');
    await hit(child.label);
    await hit('确认用药');
    await hit('用药提醒与复核');
    expect(find.textContaining('虚构甲'), findsNothing);
    if (!cold) {
      await create('虚构丙', '06:00 19:00');
      await hit('跳过这一次');
    }
    await see('19:00 · 虚构丙 · 跳过');
    if (cold) {
      grant = true;
      await hit('开启前台通知');
      await see('关闭前台通知');
    }
    link.offline = true;
    await hit('前一天');
    await see('未能核实权限');
    expect(find.textContaining('虚构丙'), findsNothing);
    if (cold) expect(MedicationAlert.current?.valid, isTrue);
    link.offline = false;
    await hit('刷新核权');
    await hit('今天');
    await see('虚构丙');
    grant = true;
    if (!cold) {
      if (Platform.isAndroid && const bool.fromEnvironment('NATIVE')) {
        mock(false);
        await see('开启前台通知');
      }
      await hit('开启前台通知');
      await see('关闭前台通知');
      final clock = DateTime.now();
      String hhmm(DateTime d) => d.toString().substring(11, 16);
      await create(
        '虚构丁',
        '${hhmm(clock)} ${hhmm(clock.add(const Duration(minutes: 1)))}',
      );
      await hit('返回');
      // Leave the plan page mounted nowhere. Only the production timer may submit.
      for (var i = 0; i < 18; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await hit('确认用药');
      await hit('用药提醒与复核');
      await see('提醒系统受理');
      expect(messages.every((m) => m.arguments == null), isTrue);
      if (!Platform.isAndroid || !const bool.fromEnvironment('NATIVE')) {
        expect(messages.where((m) => m.method == 'showLocal'), hasLength(1));
      }
      await hit('返回手记');
      await see('本机历史 · 0 条');
      await hit('用药提醒与复核');
    }
    if (MedicationAlert.current != null) await hit('关闭前台通知');
    if (MedicationAlert.current == null) await hit('开启前台通知');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    expect(MedicationAlert.current, isNull);
    expect(find.textContaining('虚构丙'), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await home();
    await hit(child.label);
    await hit('确认用药');
    await hit('用药提醒与复核');
    await see('虚构丙');
    await hit('开启前台通知');
    await see('关闭前台通知');
    link.revoked = true;
    await see('未能核实权限');
    expect(find.textContaining('虚构丙'), findsNothing);
    expect(MedicationAlert.current, isNull);
    if (cold) {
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
      await hit('本人 · 确认用药');
      await hit('用药提醒与复核');
      await see('当天没有安排');
    }
  });
}
