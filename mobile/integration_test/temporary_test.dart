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
  testWidgets('临时照护', (t) async {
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
    const worker = String.fromEnvironment('WORKER');
    final repo = IdentityRepository(ApiClient(link), vault);
    ProviderContainer container() => ProviderContainer(
      overrides: [identityProvider.overrideWithValue(repo)],
    );
    var c = container();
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
        i < 100 && find.textContaining(text).evaluate().isEmpty;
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

    Future<void> verifyWrite(String expected) async {
      for (var i = 0; i < 60; i++) {
        if (find.textContaining(expected).evaluate().isNotEmpty) return;
        if (find.textContaining('未能确认').evaluate().isNotEmpty) {
          await hit('重新核权');
          await hit('按原时间重试');
          break;
        }
        await t.pump(const Duration(milliseconds: 100));
      }
      await see(expected);
    }

    if (first) {
      await repo.login('1390000$n', 'fictional-test-$n');
      await open();
      await hit('临时照护');
      await see('照护者秧秧 ID');
      await t.enterText(find.byType(TextField).last, worker);
      await hit('我们的小家 · 档案 1 · 豆豆');
      await hit('照护者 · 临时照护');
      await hit('查看和代记');
      await hit('预览照护范围');
      await see('可读 ·');
      await hit('发送照护邀请');
      await see('仅交给');
      final code = t
          .widget<Text>(find.textContaining('确认码 ').first)
          .data!
          .split(' ')
          .last;
      await hit('返回照护权限');
      await see('等待对方领码');
      await t.pumpWidget(const SizedBox.shrink());
      c.dispose();
      c = container();
      await repo.login('1390000${n + 2}', 'fictional-test-${n + 2}');
      await vault.write(
        key: 'temporary-check',
        value: sha256
            .convert(
              (await vault.read(key: IdentityRepository.sessionKey))!.codeUnits,
            )
            .toString(),
      );
      await open();
      await hit('临时照护');
      await see('12 位确认码');
      await t.enterText(find.byType(TextField).first, code);
      await hit('核对临时邀请');
      await hit('接受照护');
      await hit('确认接受');
      await hit('确认接手');
      await see('已接手 · 照护中');
      expect(find.text('筛选交班清单'), findsNothing);
      await hit('睡眠记录');
      await hit('确认现在入睡');
      await verifyWrite('已记录入睡');
      await see('记录人 · 家人${n + 2}');
      link.offline = true;
      await see('暂存现在入睡');
      expect(find.textContaining('记录人 ·'), findsNothing);
      link.offline = false;
      await hit('重新核权');
      await see('记录人 · 家人${n + 2}');
    } else {
      final token = (await vault.read(key: IdentityRepository.sessionKey))!;
      expect(
        await vault.read(key: 'temporary-check') ==
            sha256.convert(token.codeUnits).toString(),
        isTrue,
      );
      await open();
      await hit('睡眠记录');
      await see('记录人 · 家人${n + 2}');
      await hit('记录醒来');
      await verifyWrite('已记录醒来');
      final api = ApiClient(link);
      final owner = await api.login(
        PasswordLogin(
          phone: '1390000$n',
          password: 'fictional-test-$n',
          device: 'ios',
        ),
      );
      final g = (await api.careGrants(owner.token)).items
          .firstWhere((g) => g.status == 'accepted');
      await api.revokeCare(CareRevocation(grantId: g.grantId), owner.token);
      await Future<void>.delayed(const Duration(seconds: 7));
      await t.pumpAndSettle();
      expect(find.textContaining('家人${n + 2}'), findsNothing);
      expect((await api.careGrants(token)).items, isEmpty);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
