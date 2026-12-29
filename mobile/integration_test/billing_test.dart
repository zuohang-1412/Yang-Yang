import 'accounts.dart';

import 'dart:io';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false, dropExit = false, failRead = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (failRead &&
        path.endsWith('/export') &&
        (!const bool.fromEnvironment('OVER_QUOTA') || body?['sample'] == 2)) {
      failRead = false;
      throw const ApiFailure('network');
    }
    final result = await super.send(method, path, body: body, token: token);
    if (body?['action'] == 'take' ||
        (dropExit && path.endsWith('/rosters') && body?['action'] == 'leave')) {
      throw const ApiFailure('network');
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('家庭付费交接', (t) async {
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
      debugPrint("tap $label");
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

    const exits = bool.fromEnvironment('EXIT_CASE');
    const phase = int.fromEnvironment('BILL_PHASE');
    const risk = bool.fromEnvironment('OVER_QUOTA');
    if (risk) {
      await link.send('POST', '/fixture/0');
      await testAccount(
        repo,
        Platform.isIOS ? '13900148961' : '13900148960',
        '小麦',
      );
    } else if (phase == 0 || phase == 1 || phase == 4 || phase == 7) {
      await repo.login(
        '${exits ? '1390014898' : '1390014899'}${phase >= 4 ? 2 : phase}',
        testPassword,
      );
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 8),
    );
    link.offline = false;
    await hit('重新连接');
    Future<void> depart(int after) async {
      await hit('家人');
      await t.pumpAndSettle();
      if (find.text('家庭管理').evaluate().isNotEmpty) {
        await hit('家庭管理');
      } else {
        if (find.text('更多服务').evaluate().isNotEmpty) {
          await hit('更多服务');
        }
        await hit('成员与退出家庭');
      }
      await t.pumpAndSettle();
      await hit('退出家庭');
      await see('本人文件 1 份');
      await see('→ $after 字节');
      await hit('暂不退出');
      await hit('退出家庭');
      link.failRead = true;
      await hit('迁移并核对');
      await see('迁移未完成');
      await hit('退出家庭');
      await hit('迁移并核对');
      await see('已核对 1 份');
      if (phase == 6) {
        await repo.authenticated(
          (a, t) =>
              a.uploadSample(const QuotaUpload(sample: 79, content: 'new'), t),
        );
        await hit('确认退出');
        await see('退出结果待核对');
        await t.tap(find.byTooltip('刷新家庭名单'));
        await t.pumpAndSettle();
        await hit('退出家庭');
        await see('本人文件 2 份');
        await hit('迁移并核对');
        await see('已核对 2 份');
      }
      link.dropExit = phase == 10;
      await hit('确认退出');
      if (link.dropExit) {
        await see('退出结果待核对');
        await t.tap(find.byTooltip('刷新家庭名单'));
        await t.pumpAndSettle();
        await see('目前没有可管理或退出的家庭');
      } else {
        await see('已退出家庭');
      }
      expect(
        (await repo.authenticated((a, t) => a.quotaUsage(t))).limitBytes,
        after,
      );
    }

    if (phase == 10) {
      await depart(5000);
      expect(
        (await repo.authenticated(
          (a, t) => a.exportSample(const QuotaSample(sample: 78), t),
        )).content,
        'private-name.jpg|preview-data|story'.padRight(6000, 'z'),
      );
      return;
    }
    if (exits && phase >= 4 && phase != 5 && phase != 6) {
      await hit('家人');
      await t.pumpAndSettle();
      if (find.text('家庭管理').evaluate().isNotEmpty) {
        await hit('家庭管理');
      } else {
        if (find.text('更多服务').evaluate().isNotEmpty) {
          await hit('更多服务');
        }
        await hit('成员与退出家庭');
      }
      await t.pumpAndSettle();
      link.offline = true;
      await hit('查看本机副本');
      if (phase >= 8) {
        final title = find.textContaining('样本 #${phase == 8 ? 77 : 78}');
        expect(title, findsOneWidget);
        await t.tap(title);
        await t.pumpAndSettle();
        expect(find.byType(SelectableText), findsOneWidget);
        expect(
          t.widget<SelectableText>(find.byType(SelectableText)).data,
          'private-name.jpg|preview-data|story'.padRight(6000, 'z'),
        );
      } else {
        await see('本账号暂无本机副本');
      }
      return;
    }
    if (phase == 6) {
      await depart(205000);
      return;
    }
    for (final name in ['提醒与免打扰', '免费额度']) {
      debugPrint('icon $name');
      final f = find.byTooltip(name);
      await Scrollable.ensureVisible(t.element(f.last));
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

    await see('个人云空间 · 5 GB');
    if (phase == 0 || phase == 2) {
      if (exits && phase == 2) {
        expect(
          (await repo.authenticated((a, t) => a.quotaUsage(t))).limitBytes,
          5000,
        );
      }
      await hit('自愿扩容 · 模拟账单');
      await hit(
        phase == 0 ? '暂估 +200 GB · 月付 · 虚构 ¥9' : '暂估 +200 GB · 年付 · 虚构 ¥90',
      );
      await hit('确认模拟购买');
      await see('生效中');
      final s = await repo.authenticated((a, t) => a.capacityStatus(t));
      expect(s.number, phase == 0 ? 1 : 2);
      final replay = await repo.authenticated(
        (a, t) => a.confirmCapacity(
          CapacityRequest(
            owner: s.owner,
            receipt: s.receipt,
            number: s.number,
            extra: s.extra,
            months: s.months,
            cents: s.cents,
          ),
          t,
        ),
      );
      expect(replay.receipt, s.receipt);
    }
    if (exits && phase == 5) {
      await hit('自愿扩容 · 模拟账单');
      await see('生效中');
    }
    if (risk) {
      Future<void> jump(int day) async {
        await link.send('POST', '/fixture/$day');
      }

      Future<void> upload(int n, int bytes) async {
        expect(
          (await repo.authenticated(
            (a, t) => a.uploadSample(
              QuotaUpload(sample: n, content: '$n'.padRight(bytes, 'x')),
              t,
            ),
          )).created,
          isTrue,
        );
      }

      await upload(1, 5000);
      await hit('家庭共享空间');
      await hit('退订模拟套餐');
      await hit('确认退订');
      await see('已退订');
      await upload(2, 500);
      await upload(3, 600);
      Future<void> revisit(int day, String prompt) async {
        await jump(day);
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('免费额度'));
        await t.pumpAndSettle();
        await see('超额提醒 · $prompt');
      }

      await revisit(31, '剩余 90 天');
      await hit('降级迁移与提醒');
      await see('剩余 90 天');
      await see('受影响 · 样本 #3');
      await hit('已阅读规则和本次提醒');
      await see('已确认提醒 1 次');
      link.failRead = true;
      await hit('导出或重试未完成项');
      await see('导出中断');
      await see('已读回核对 1 / 2');
      await hit('导出或重试未完成项');
      await see('已读回核对 2 / 2');
      await revisit(120, '最后一天');
      await hit('降级迁移与提醒');
      await see('应用内提醒记录 2 条');
      await see('已确认提醒 1 次');
      await see('剩余 1 天');
      await hit('已阅读规则和本次提醒');
      await see('已确认提醒 2 次');
      await revisit(122, '迁移期已到');
      await hit('降级迁移与提醒');
      await see('已到期，可复核');
      await hit('复核并隔离超额模拟副本');
      await see('已隔离 · 样本 #2');
      await see('已读回核对 2 / 2');
      expect(
        (await repo.authenticated((a, t) => a.quotaUsage(t))).usedBytes,
        5000,
      );
      link.offline = true;
      expect(
        (await repo.exitCopies()).values,
        contains('3'.padRight(600, 'x')),
      );
      return;
    }
    await hit('家庭共享空间');
    final sample = 'private-name.jpg|preview-data|story'.padRight(6000, 'z');
    Future<void> cancel() async {
      await hit('刷新共享空间');
      await hit('退订模拟套餐');
      await see('预计本人超额 1000 字节');
      await hit('暂不退订');
      await hit('退订模拟套餐');
      await hit('确认退订');
      await see('已退订');
      expect(
        (await repo.authenticated((a, t) => a.quotaUsage(t))).limitBytes,
        205000,
      );
    }

    switch (phase) {
      case 0:
        await see('剩余 200000 字节');
        if (exits) {
          await repo.authenticated(
            (a, t) =>
                a.uploadSample(QuotaUpload(sample: 77, content: sample), t),
          );
          await cancel();
        }
      case 2:
        await see('禾乙');
        await hit('设限邀请');
        await t.enterText(find.byKey(const ValueKey('pool-limit')), '2');
        await t.pumpAndSettle();
        await hit('确认上限');
        await see('待接受');
        await hit('转移付费人');
        await see('家庭档 200 GB · 年付 · 虚构 ¥90');
        await see('不自动续费');
        await hit('确认发出');
        await see('等待接手确认');
        await repo.authenticated(
          (a, t) => a.uploadSample(QuotaUpload(sample: 77, content: sample), t),
        );
      case 1:
        await hit('接受共享');
        await see('共享中');
        await hit('接手付费');
        await see('家庭档 200 GB · 年付 · 虚构 ¥90');
        await see('不自动续费');
        await hit('确认接手');
        await see('未能核对');
        await hit('刷新共享空间');
        await see('已接受，待生效');
        final pending = await repo.authenticated((a, t) => a.familyPool(t));
        expect(pending.bills.single.payer, isNot(pending.owner));
        expect(
          DateTime.parse(pending.bills.single.effective),
          exits ? DateTime.utc(2026, 11, 26) : DateTime.utc(2027, 1, 26),
        );
      case 3:
        await see('付费人已变更');
        await see('剩余 199000 字节');
        final v = await repo.authenticated((a, t) => a.familyPool(t));
        expect(v.bills.single.payer, v.owner);
        await expectLater(
          repo.authenticated(
            (a, t) => a.exportSample(const QuotaSample(sample: 77), t),
          ),
          throwsA(isA<ApiFailure>()),
        );
        if (exits) {
          await repo.authenticated(
            (a, t) =>
                a.uploadSample(QuotaUpload(sample: 78, content: sample), t),
          );
          await see('付费人已变更');
          return;
        }
        await hit('退出共享');
        await see('付费人已变更');
      case 5:
        if (exits) {
          await cancel();
        }
        await see('付费人已变更');
        expect(
          (await repo.authenticated(
            (a, t) => a.exportSample(const QuotaSample(sample: 77), t),
          )).content,
          sample,
        );
      case 7:
      case 4:
        await see('暂无共享邀请');
        expect(
          (await repo.authenticated((a, t) => a.familyPool(t))).bills,
          isEmpty,
        );
        expect(find.text('付费人已变更'), findsNothing);
    }
    debugPrint('BILL_OK $phase android=${Platform.isAndroid}');
  });
}
