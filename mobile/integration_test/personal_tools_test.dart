import 'accounts.dart';

import 'package:flutter/services.dart' show MethodChannel;

import 'package:uuid/uuid.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp(
      'preparing|pregnant|备孕|孕期|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
    ).hasMatch('$path $body')) {
      fail('意外外发个人选择');
    }
    if (offline) throw const ApiFailure('network');

    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('本人个人入口', (t) async {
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

    // Use a disposable family. Seed tests.seed_registration_consent for the
    // fictional parent after pairing, before adding the elder fixture.
    const mode = String.fromEnvironment('MODE', defaultValue: 'start');
    const restore = mode != 'start';
    const reminders = MethodChannel('yangyang/reminders');
    final messenger = t.binding.defaultBinaryMessenger;
    var notifications = 0;
    messenger.setMockMethodCallHandler(reminders, (call) async {
      if (call.method.startsWith('show')) notifications++;
      return call.method == 'authorized' ? true : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminders, null);
      expect(notifications, 0);
    });
    final suffix = Platform.isIOS ? '7' : '8';
    final phone = '1390014701$suffix',
        partner = '1390014702$suffix',
        elder = '1390014703$suffix';
    if (!restore) {
      await testAccount(repo, phone, '虚构本人');
      final api = ApiClient(link);
      final peer = await testSession(api, partner, '虚构伴侣');
      final other = await testSession(api, elder, '虚构长辈');
      if ((await api.myFamilies(peer.token)).items.isEmpty) {
        final inv = await api.invitePartner(
          PartnerRequest(
            yangyangId: (await repo.diaryOwner())!,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          peer.token,
        );
        await repo.authenticated(
          (a, t) => a.acceptPartner(
            InvitationAction(invitationId: inv.invitationId),
            t,
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 10));
      }
      await repo.authenticated((a, t) async {
        final h = (await a.myFamilies(t)).items.single;
        if (h.children.isEmpty) {
          final permit = await a.checkChildRegistration(
            RosterCheck(familyId: h.familyId, rosterVersion: h.rosterVersion),
            t,
          );
          await a.registerChild(
            ChildRequest(
              familyId: h.familyId,
              rosterVersion: h.rosterVersion,
              requestId: const Uuid().v4(),
              consentId: permit.consentId,
              nickname: '虚构测试',
              parentRole: 'mother',
            ),
            t,
          );
        }
        if ((await a.localFamilies(other.token)).items.isEmpty) {
          final home = (await a.myFamilies(t)).items.single;
          final invite = await a.inviteElder(
            ElderRequest(
              familyId: h.familyId,
              childRef: home.children.single.childRef,
              rosterVersion: home.rosterVersion,
              yangyangId: other.profile.yangyangId,
              role: 'maternal_grandmother',
              requestId: const Uuid().v4(),
            ),
            t,
          );
          await a.decideElder(
            ElderDecision(
              invitationId: invite.invitationId,
              decision: 'accept',
            ),
            other.token,
          );
        }
      });
    }
    link.offline = restore;
    Future<void> launch() async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('小家 · 个人工具');
      expect(find.textContaining('当前入口'), findsNothing);
      await hit('小家 · 个人工具');
    }

    await launch();
    if (mode == 'pause') {
      await see('胎动 · 2023-12-31 23:59:58 至 未结束');
      await hit('更正或补记时间');
      await t.enterText(find.byType(TextField).last, '2024-01-01 00:00:03');
      await hit('保存时间');
      await see('用时 5 秒');
      await hit('宫缩');
      await see('宫缩 · 2023-12-31 23:59:59 至 未结束');
      await hit('结束宫缩计时');
      await see('开始宫缩计时');
      await hit('胎动');
      await see('用时 5 秒');
      await hit('撤销记录');
      await hit('确认撤销');
      await see('暂无胎动记录');
      await hit('宫缩');
      await see('宫缩 · 2023-12-31 23:59:59 至');
      await hit('启用个人经期记录');
      await see('2024-02-29 至 未填结束日');
      await hit('更正或补记结束');
      await t.enterText(find.byType(TextField).first, '2024-02-28');
      await t.enterText(find.byType(TextField).last, '2024-03-03');
      await hit('保存更正');
      await see('2024-02-28 至 2024-03-03');
      await hit('暂停并关闭入口');
      await see('入口已关闭');
      return;
    }
    await see('入口已关闭');
    if (restore) {
      link.offline = false;
      Navigator.of(t.element(find.text('入口已关闭'))).pop();
      await t.pumpAndSettle();
      await hit('重新连接');
      await hit('小家 · 个人工具');
      await see('入口已关闭');
      await hit('启用个人经期记录');
      await see('2024-02-28 至 2024-03-03');
      await hit('选择孕期');
      await hit('宫缩');
      await see('宫缩 · 2023-12-31 23:59:59 至');
      await hit('撤销记录');
      await hit('确认撤销');
      await see('暂无宫缩记录');
      await hit('启用个人经期记录');
      await hit('删除记录');
      await hit('确认删除');
      await see('暂无记录');
      await hit('暂停并关闭入口');
      await see('入口已关闭');
      return;
    }
    await hit('启用个人经期记录');
    await see('暂无记录');
    await t.enterText(find.byType(TextField).first, '2024-02-29');
    await hit('保存记录');
    await see('2024-02-29 至 未填结束日');
    await hit('选择备孕');
    await see('当前入口 · 备孕');
    await hit('选择孕期');
    await see('当前入口 · 孕期');
    for (final label in ['胎动', '宫缩']) {
      if (label == '宫缩') {
        await hit(label);
      }
      await hit('开始$label计时');
      await see('结束$label计时');
      await hit('更正或补记时间');
      await t.enterText(
        find.byType(TextField).first,
        label == '胎动' ? '2023-12-31 23:59:58' : '2023-12-31 23:59:59',
      );
      await hit('保存时间');
      await see('至 未结束');
    }
    await hit('启用个人经期记录');
    await see('2024-02-29 至 未填结束日');
    IdentityRepository.receiptScope.value++;
    await t.pumpAndSettle();
    await see('请返回后重新打开');
    expect(find.textContaining('孕期'), findsNothing);
    for (final number in [partner, elder, phone]) {
      await repo.login(number, testPassword);
      await t.pumpAndSettle();
      expect(find.textContaining('当前入口'), findsNothing);
      final calendar = await repo.authenticated(
        (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
      );
      expect(
        RegExp(
          '备孕|孕期|pregnant|preparing|经期|2024-02|2024-03|胎动|宫缩|movement|contraction|2023-12',
        ).hasMatch(calendar.toJson().toString()),
        isFalse,
      );
      await launch();
      if (number != phone) {
        await see('入口已关闭');
        await hit('启用个人经期记录');
        await see('暂无记录');
        await hit('选择孕期');
        await see('暂无胎动记录');
        await hit('宫缩');
        await see('暂无宫缩记录');
        expect(find.textContaining('2024-02'), findsNothing);
        await hit('暂停并关闭入口');
        await see('入口已关闭');
      } else {
        await see('2024-02-29 至 未填结束日');
        await hit('选择孕期');
        await see('胎动 · 2023-12-31 23:59:58 至 未结束');
      }
    }
  });
}
