import 'package:crypto/crypto.dart';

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
  int leaked = 0;
  bool lose = false;
  bool offline = false;
  final paths = <String>[];

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (body.toString().contains('未选私密')) {
      leaked++;
      throw StateError('未选内容外发');
    }
    paths.add(path);
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('medication-history') &&
        result.toString().contains('未选私密')) {
      leaked++;
    }
    if (lose &&
        (path.endsWith('medication-share') ||
            path.endsWith('medication-withdraw'))) {
      lose = false;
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
  testWidgets('同步照护记录', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    addTearDown(() => expect(link.leaked, 0));

    const phase = int.fromEnvironment('PHASE');
    const first = phase % 2 == 1;
    const n = first ? 9651 : 9652;
    final repo = IdentityRepository(ApiClient(link), vault);
    final c = ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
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

    if (phase <= 2) await repo.login('1390000$n', 'fictional-test-$n');
    final token = (await vault.read(key: IdentityRepository.sessionKey))!;
    final digest = sha256.convert(token.codeUnits).toString();
    if (phase <= 2) {
      await vault.write(key: 'care-check', value: digest);
    } else {
      expect(await vault.read(key: 'care-check') == digest, isTrue);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('按人选择首页');
    await hit('常用记录');
    await see(' · 豆豆（');
    await hit(t.widget<Text>(find.textContaining(' · 豆豆（').first).data!);
    await hit('确认用药');
    await see('本机历史');
    if (phase <= 2) {
      await t.enterText(find.byType(TextField).first, first ? '模拟甲' : '模拟乙');
      await t.enterText(
        find.byType(TextField).last,
        first ? '2025-01-01 23:50:00' : '2025-01-02 00:20:00',
      );
      await hit('核对用药');
      await hit('确认已用药');
      await see('本机历史 · 1');
    }
    if (phase == 3) {
      await see('本机历史 · 1');
      await t.enterText(find.byType(TextField).first, '未选私密');
      await t.enterText(find.byType(TextField).last, '2025-02-01 10:00:00');
      await hit('核对用药');
      await hit('确认已用药');
      await see('本机历史 · 2');
      link.offline = true;
      await hit('同步这一条');
      await see('刷新核权');
      link.offline = false;
      link.paths.clear();
      await hit('刷新核权');
    }
    if (phase == 2 || phase == 3) {
      link.lose = true;
      await hit('同步这一条');
      await see('刷新核权');
      await hit('刷新核权');
      await hit('核对并重试同步这一条');
      await see('已同步本条');
      expect(
        link.paths.where((p) => p.endsWith('medication-share')),
        hasLength(2),
      );
      final index = link.paths.indexOf('/v1/medication-share');
      expect(index, greaterThan(0));
      expect(link.paths[index - 1], '/v1/medication-history');
    }
    if (phase == 5) {
      // 此轮只撤回最早的模拟甲。新增离线记录保持本机私密。
      Future<void> withdrawA() async {
        await see('模拟甲');
        final action = find.text('撤销误记').last;
        await Scrollable.ensureVisible(t.element(action), alignment: 0.5);
        await t.pumpAndSettle();
        await t.tap(action);
        await see('撤销这笔误记？');
        expect(find.textContaining('模拟甲'), findsOneWidget);
        await hit('确认撤销');
      }

      link.offline = true;
      await t.enterText(find.byType(TextField).first, '离线虚构丙');
      await t.enterText(find.byType(TextField).last, '2025-01-02 00:10:00');
      await hit('核对用药');
      await see('输入仅暂留本页');
      link.offline = false;
      link.paths.clear();
      await hit('刷新核权');
      await see('离线虚构丙');
      await hit('核对用药');
      await see('模拟甲');
      await hit('已核对，另记一次');
      await see('本机历史 · 3');
      expect(link.paths.any((p) => p.endsWith('medication-share')), isFalse);
      link.lose = true;
      await withdrawA();
      await hit('刷新核权');
      await see('撤销待核对');
      await withdrawA();
      await see('已撤销误记');
      return;
    }
    if (phase == 6) {
      await hit('核对本家同步记录');
      await see('已撤销 · 模拟甲');
      expect(find.textContaining('相近待复核'), findsNothing);
      expect(find.textContaining('未选私密'), findsNothing);
      await hit('返回');
      return;
    }
    if (phase >= 3) {
      await hit('核对本家同步记录');
      await see('相近待复核');
      await see('模拟甲');
      await see('模拟乙');
      if (phase == 4) {
        expect(find.textContaining('未选私密'), findsNothing);
        link.lose = true;
        await hit('撤销误记');
        await hit('确认撤销');
        await hit('刷新核权');
        await see('撤销待核对');
        await hit('撤销误记');
        await hit('确认撤销');
        await see('已撤销误记');
      }
    }
    await hit('返回');
    if (phase <= 2) {
      await hit('记录一次喂养（按授权共享）');
      await see('喂养记录');
      await t.enterText(find.byType(TextField).first, '125');
      await hit('确认保存本次喂养');
      if (!first) await hit('合并到这次并保留署名');
      await see('125.0 毫升');
      await hit('返回');
      await hit('记录入睡或醒来（按授权共享）');
      await see('睡眠记录');
      await hit(first ? '确认现在入睡' : '记录醒来');
      await see(first ? '已记录入睡' : '已记录醒来');
    }
  });
}
