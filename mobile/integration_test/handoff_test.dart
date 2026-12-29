import 'package:crypto/crypto.dart';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'care_route.dart';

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
  testWidgets('换班交接', (t) async {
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
    const first = phase % 2 == 1;
    const n = first ? 9711 : 9713;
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
      await vault.write(key: 'handoff-check', value: digest);
    } else {
      expect(await vault.read(key: 'handoff-check') == digest, isTrue);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await see('按人选择首页');

    if (phase >= 3) {
      await hit('全部待办');
      await hit('准备交班');
    } else {
      await hit('家人');
      await openGrantRoute(t);
    }
    Future<void> inspect() async {
      await hit('筛选交班清单');
      await see('实记 · 1 条');
      await see('与家人核对孩子是否已醒');
      expect(find.textContaining('喂养'), findsNothing);
      expect(find.textContaining('药箱'), findsNothing);
      await hit('回查最近原记录');
      await see('原记录 · 睡眠中 · 家人9711');
      await hit('仅本班');
      expect(find.textContaining('原记录 ·'), findsNothing);
      await see('实记 · 0 条');
      expect(find.textContaining('是否已醒'), findsNothing);
      await hit('全部可读时段');
      await see('实记 · 1 条');
      if (first) {
        await hit('睡眠中 · 家人9711');
        await hit('与家人核对孩子是否已醒');
      } else {
        await see('已收到 ·');
      }
      link.offline = true;
      await see('清单已隐藏');
      expect(find.textContaining('本机整理 ·'), findsNothing);
      expect(find.textContaining('实记 ·'), findsNothing);
      expect(find.textContaining('待办 ·'), findsNothing);
      link.offline = false;
      await hit('清单已隐藏，重新核权');
      await see('实记 · 1 条');
      if (first) {
        await hit('核对所选');
        await hit('确认发送');
        await see('已发送 ·');
      }
      await hit('返回');
    }

    if (phase == 1) {
      await hit('为豆豆安排照护');
      await hit('家人9713 · 姥姥');
      await hit('饮食');
      await hit('预览照护范围');
      await hit('发送照护邀请');
      await hit('按接班人身份预览');
      await see('暂无记录');
      await hit('返回');
      await hit('撤回照护邀请');
      await hit('确认撤回');
      await see('已撤销');
      await hit('为豆豆安排照护');
      await hit('家人9713 · 姥姥');
      await hit('查看和代记');
      await hit('允许回看开始当天零点以来的实记');
      await hit('预览照护范围');
      await see('可读 ·');
      await hit('发送照护邀请');
      await see('等待对方接受');
      await inspect();
      await hit('按接班人身份预览');
      await see('睡眠中 ·');
      await see('记录人 · 家人9711');
      expect(find.text('记录醒来'), findsNothing);
    } else if (phase == 2) {
      await hit('接受照护');
      await hit('确认接受');
      await see('已接受 · 待交接');
      await inspect();
      await hit('睡眠记录');
      await see('记录人 · 家人9711');
      expect(find.text('记录醒来'), findsNothing);
      await hit('返回');
      await hit('确认接手');
      await see('已接手 · 照护中');
      await hit('睡眠记录');
      await hit('记录醒来');
      await see('已记录醒来');
      link.offline = true;
      await see('暂存现在入睡');
      expect(find.textContaining('已结束 ·'), findsNothing);
      await hit('暂存现在入睡');
      await see('已暂存本机');
      await Future<void>.delayed(const Duration(seconds: 6));
      await t.pump();
      expect(link.blocked, greaterThan(1));
      link.offline = false;
      await hit('重新核权');
      await see('待核验草稿');
      expect(link.writes, 0);
    } else if (phase == 3) {
      await see('已接手 · 照护中');
      await hit('筛选交班清单');
      await see('实记 · 0 条');
      await hit('重新选发');
      await see('醒来记录人');
      await hit('回查最近原记录');
      await see('醒来时间 ·');
      await see('原记录 · 入睡 · 家人9711');
      await see('醒来记录人 家人9713');
      await hit('收起原记录');
      await t.ensureVisible(find.byType(CheckboxListTile).first);
      await t.pumpAndSettle();
      await t.tap(find.byType(CheckboxListTile).first);
      await hit('核对所选');
      await hit('确认发送');
      await see('已发送 ·');
      await see('实记 · 1 条');
      await hit('返回');
      await hit('按接班人身份预览');
      await see('已结束 · 最近 30 次以内');
      expect(find.textContaining(' · 家人9713'), findsWidgets);
      await hit('返回');
      await hit('撤销照护');
      await hit('确认撤销');
      await see('撤销时间 ·');
      await see('已撤销');
    } else {
      await see('已撤销');
      expect(find.textContaining('已撤销'), findsNWidgets(2));
      expect(find.text('睡眠记录'), findsNothing);
      expect(find.text('确认接手'), findsNothing);
    }
    expect(link.writes, 0);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
