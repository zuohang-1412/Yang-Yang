import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'accounts.dart';

import 'package:yangyang/features/parenting.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

class _Link extends Transport {
  bool offline = false, removed = false;
  bool reject = true;
  int blocked = 0;
  bool privateData = false;
  final submissions = <Map<String, dynamic>?>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path == '/v1/knowledge/parenting') {
      if (token != null || (method == 'GET' && body != null)) {
        privateData = true;
      }
      if (method == 'POST') {
        submissions.add(body);
        if (reject) {
          reject = false;
          throw const ApiFailure('network');
        }
      }
    }
    if (offline) {
      blocked++;
      throw const ApiFailure('network');
    }
    final response = await super.send(method, path, body: body, token: token);
    if (removed && path == '/v1/knowledge/parenting' && method == 'GET') {
      response['stages'] = '婴儿,幼儿,学龄前';
    }
    return response;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('本机百科分阶段核对', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);

    const phase = int.fromEnvironment('PHASE');
    const first = phase == 1;
    const n = int.fromEnvironment('FIXTURE');

    final repo = IdentityRepository(ApiClient(link), vault);
    ProviderContainer container() => ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(repo),
        parentingTransport.overrideWithValue(link),
      ],
    );
    final c = container();
    addTearDown(() => c.dispose());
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
        i < 120 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    expect(Transport.origin, 'http://127.0.0.1:19354');
    expect(n, anyOf(9365, 9363));
    const key = 'parenting-session';
    Future<String> fingerprint() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (first) {
      await testAccount(repo, '1390000$n', '百科甲');
      await vault.write(key: key, value: await fingerprint());
    } else {
      expect(await fingerprint(), await vault.read(key: key));
    }
    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('个人空间'));
      await hit('个人工具');
      await hit('按人管理健康档案');
      await hit('查育儿知识百科');
      await see('推荐阅读');
      debugPrint(
        '目录核对 ${DateTime.now().toUtc()} 离线 ${find.textContaining("目录不可用").evaluate().length} 阶段 ${find.textContaining("每日建议").evaluate().length}',
      );
      await see('14–17');
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.textContaining('开发服务已收件'), findsNothing);
    }

    await open();
    if (!first) {
      await t.pumpWidget(const SizedBox.shrink());
      await repo.signOut();
      await testAccount(repo, '1390000${n + 1}', '百科乙');
      await open();
    }

    await t.enterText(find.byType(TextField), '睡眠');
    await hit('新生儿');
    expect(find.textContaining('12–16'), findsNothing);
    await hit('新生儿睡眠 · 0–3 个月');
    await see('2024-05-15');
    await see('cdc.gov');
    await see('2026-12-31');
    await hit('提交范围有误');
    await see('未确认收件');
    await hit('提交范围有误');
    await see('开发服务已收件 · CDC-20240515-1 · 新生儿睡眠 · 范围有误');
    await hit('婴儿');
    await see('12–16');
    expect(find.textContaining('14–17'), findsNothing);
    expect(link.blocked, 0);
    expect(link.privateData, isFalse);
    expect(
      link.submissions,
      List.filled(2, {
        'stage': '新生儿',
        'edition': 'CDC-20240515-1',
        'reason': '范围有误',
      }),
    );
    if (first) return;
    await hit('新生儿');
    await hit('新生儿睡眠 · 0–3 个月');
    link.removed = true;
    await hit('刷新公开目录');
    await see('暂无匹配');
    expect(find.textContaining('14–17'), findsNothing);
    await t.enterText(find.byType(TextField), '');
    await hit('全部');
    await see('11–14');
    expect(find.textContaining('14–17'), findsNothing);
    link.offline = true;
    await hit('刷新公开目录');
    await see('目录不可用');
    expect(find.textContaining('11–14'), findsNothing);
    expect(link.blocked, greaterThan(0));
    await t.pumpWidget(
      MaterialApp(
        home: Parenting(key: UniqueKey(), clock: () => DateTime.utc(2027, 2)),
      ),
    );
    await see('暂无匹配的有效资料');
  });
}
