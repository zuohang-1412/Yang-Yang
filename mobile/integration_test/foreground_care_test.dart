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
  bool offline = false;
  int blocked = 0, writes = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/sleep-start')) writes++;
    if (offline) {
      blocked++;
      throw const ApiFailure('network');
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('双端前台换班', (t) async {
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
    const first = phase == 1 || phase == 3;
    const n = int.fromEnvironment('FIXTURE');
    const owner = bool.fromEnvironment('OWNER');
    final repo = IdentityRepository(ApiClient(link), vault);
    ProviderContainer container() => ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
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
        i < 1800 && find.textContaining(text).evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(text), findsWidgets, reason: text);
    }

    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await hit('家人');
      await hit(find.text('更多服务').evaluate().isNotEmpty ? '更多服务' : '照护与共享');
      await hit('照护权限');
      await see('临时照护');
    }

    final account = owner ? n : n + 2;
    const key = 'foreground-session';
    Future<String> fingerprint() async => sha256
        .convert(
          (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
        )
        .toString();
    if (first) {
      await repo.login('1390000$account', 'fictional-test-$account');
      await vault.write(key: key, value: await fingerprint());
    } else {
      expect(await fingerprint(), await vault.read(key: key));
    }
    if (phase == 3) {
      if (owner) {
        await t.pumpWidget(
          UncontrolledProviderScope(container: c, child: const YangYangApp()),
        );
        await see('按人选择首页');
        await hit('常用记录');
        await see(' · 豆豆（');
        await hit(t.widget<Text>(find.textContaining(' · 豆豆（').first).data!);
        await hit('记录一次喂养（按授权共享）');
        await see('最近同步');
        await t.enterText(find.byType(TextField).first, '125');
        await hit('确认保存本次喂养');
        await see('喂养已保存');
      } else {
        await open();
        await see('已接手 · 照护中');
        await hit('喂养记录');
        await see('最近同步');
        await t.enterText(find.byType(TextField).first, '125');
        debugPrint('food ready');
        await see('有新实记');
        await see('记录人 · 家人$n');
        expect(find.text('125'), findsOneWidget);
        await hit('确认保存本次喂养');
        await see('可能是同一次喂养');
        await t.pump(const Duration(seconds: 6));
        await hit('合并到这次并保留署名');
        await see('喂养已保存');
      }
      await t.pumpWidget(const SizedBox.shrink());
      return;
    }
    await open();
    if (!owner && first && find.text('确认接手').evaluate().isNotEmpty) {
      await hit('确认接手');
    }
    await hit(owner ? '按接班人身份预览' : '睡眠记录');
    await see('最近同步');
    expect(find.textContaining('有新实记'), findsNothing);
    if (const bool.fromEnvironment('OVERNIGHT')) {
      await see('再次入睡 20');
      await see('· 家人$n');
      if (!owner && first) {
        await hit('补记夜醒');
        final now = DateTime.now();
        String ago(int seconds) => now
            .subtract(Duration(seconds: seconds))
            .toString()
            .split('.')
            .first;
        await t.enterText(find.byType(TextField).first, ago(8));
        await t.enterText(find.byType(TextField).at(1), ago(3));
        link.offline = true;
        await hit('保存夜醒与再次入睡');
        await see('本机草稿待核验');
      } else if (!owner) {
        await see('待核验草稿');
        await hit('按原时间重试');
        await see('已补记夜醒');
        await hit('记录醒来');
        await see('已记录醒来');
      }
      if (!first) {
        await see('醒来 20');
        expect(find.textContaining('再次入睡 20'), findsNWidgets(2));
        await see('共 ');
        final lines = t
            .widgetList<Text>(find.textContaining('再次入睡 20'))
            .map((w) => w.data!)
            .toList();
        expect(lines.first, endsWith('· 家人$n'));
        expect(lines.last, endsWith('· 家人${n + 2}'));
        final started = t
            .widget<Text>(find.textContaining('入睡 20').first)
            .data!;
        final ended = t.widget<Text>(find.textContaining('醒来 20').first).data!;
        expect(started, endsWith('· 家人$n'));
        expect(ended, endsWith('· 家人${n + 2}'));
        final dates = RegExp(r'20\d\d-\d\d-\d\d');
        final day1 = dates.firstMatch(started)![0]!;
        final day2 = dates.firstMatch(ended)![0]!;
        expect(day1, isNot(day2));
        int minutes(String prefix) {
          final text = t.widget<Text>(find.textContaining(prefix).first).data!;
          return int.parse(RegExp(r'(\d+) 分钟').firstMatch(text)![1]!);
        }

        final a = minutes('$day1 · '),
            b = minutes('$day2 · '),
            total = minutes('共 ');
        expect(a + b, total);
        debugPrint(
          'overnight $started $lines $ended $day1=$a $day2=$b total=$total',
        );
        const expected = int.fromEnvironment('EXPECTED_TOTAL');
        if (expected > 0) {
          expect(total, expected);
          expect(a, const int.fromEnvironment('EXPECTED_FIRST'));
        }
      }
      if (owner) expect(find.text('补记夜醒'), findsNothing);
      debugPrint('overnight passed owner=$owner phase=$phase');
      await t.pumpWidget(const SizedBox.shrink());
      return;
    }
    if (first && owner) {
      debugPrint('observer ready');
      await see('有新实记');
      await see('记录人 · 家人${n + 2}');
      await t.pump(const Duration(seconds: 7));
      expect(find.textContaining('有新实记'), findsNothing);
      await see('有新实记');
      await see('醒来 20');
      debugPrint('observed both');
    } else if (first) {
      await hit('确认现在入睡');
      await see('已记录入睡');
      await t.pump(const Duration(seconds: 16));
      await hit('记录醒来');
      await see('已记录醒来');
    } else {
      await see('醒来 20');
      link.offline = true;
      await see('可能过期');
      expect(find.textContaining('醒来 20'), findsNothing);
      link.offline = false;
      await see('醒来 20');
      expect(find.textContaining('有新实记'), findsNothing);
      expect(link.writes, 0);
      if (owner) {
        await hit('返回');
        await t.tap(find.byTooltip('刷新照护权限'));
        await t.pumpAndSettle();
        await hit('撤销照护');
        await hit('确认撤销');
      } else {
        debugPrint('waiting revoke');
        await see('临时照护');
        expect(find.textContaining('醒来 20'), findsNothing);
      }
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
