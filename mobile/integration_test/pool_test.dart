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
  bool offline = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('三账号家庭共享空间', (t) async {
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

    const phase = int.fromEnvironment('POOL_PHASE');
    if (phase == 0 || phase == 1 || phase == 4) {
      await repo.login('1390014899${phase == 4 ? 2 : phase}', testPassword);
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
    if (phase == 0) {
      await hit('自愿扩容 · 模拟账单');
      await hit('暂估 +200 GB · 年付 · 虚构 ¥90');
      await hit('确认模拟购买');
      await see('生效中');
    }
    await hit('家庭共享空间');
    final sample = 'private-name.jpg|preview-data|story'.padRight(6000, 'z');
    switch (phase) {
      case 0:
        await see('剩余 200000 字节');
        await see('禾乙');
        await see('禾丙');
        for (var i = 0; i < 2; i++) {
          await hit('设限邀请');
          await t.enterText(find.byKey(const ValueKey('pool-limit')), '2');
          await t.pumpAndSettle();
          await hit('确认上限');
          await see('待接受');
        }
        expect(find.textContaining('待接受'), findsNWidgets(2));
      case 1:
        await hit('接受共享');
        await see('共享中');
        final result = await repo.authenticated(
          (a, t) => a.uploadSample(QuotaUpload(sample: 77, content: sample), t),
        );
        expect(result.created, isTrue);
        await hit('刷新共享空间');
        await see('本人共享用量 1000 字节');
      case 2:
        await see('剩余 199000 字节');
        await see('已用 1000 字节');
        expect(find.textContaining('private-name'), findsNothing);
        expect(
          (await repo.authenticated((a, t) => a.quotaUsage(t))).files,
          isEmpty,
        );
        await expectLater(
          repo.authenticated(
            (a, t) => a.exportSample(const QuotaSample(sample: 77), t),
          ),
          throwsA(isA<ApiFailure>()),
        );
      case 3:
        await see('本人共享用量 1000 字节');
        await hit('退出共享');
        await see('暂无共享邀请');
        expect(
          (await repo.authenticated((a, t) => a.quotaUsage(t))).limitBytes,
          5000,
        );
        expect(
          (await repo.authenticated(
            (a, t) => a.exportSample(const QuotaSample(sample: 77), t),
          )).content,
          sample,
        );
      case 4:
        await see('待接受');
        expect(find.text('调整上限'), findsNothing);
        await hit('拒绝共享');
        await see('暂无共享邀请');
        expect(
          (await repo.authenticated((a, t) => a.quotaUsage(t))).limitBytes,
          5000,
        );
      default:
        fail('unknown phase');
    }
    debugPrint('POOL_OK $phase android=${Platform.isAndroid}');
  });
}
