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

import 'package:yangyang/features/food_batch.dart';

class _Repo extends IdentityRepository {
  _Repo(super.api, super.vault);
  bool drop = false;
  @override
  Future<FoodBook> foodBook(
    String target,
    int revision, {
    List<String>? entry,
  }) async {
    final result = await super.foodBook(target, revision, entry: entry);
    if (drop && entry != null) {
      drop = false;
      throw const ApiFailure('network');
    }
    return result;
  }
}

class _Link extends Transport {
  String target = '';
  int writes = 0, rows = -1;
  bool leaked = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/feed-record') ||
        path.endsWith('/milk-record') ||
        path.contains('inventory')) {
      writes++;
    }
    if (body.toString().contains('虚构罐底')) leaked = true;
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/feed-history')) {
      target = body!['target'] as String;
      rows = (result['items'] as List).length;
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('同批分罐与冲调', (t) async {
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

    final repo = _Repo(ApiClient(link), vault);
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
      if (f.last.hitTestable().evaluate().isEmpty) {
        await Scrollable.ensureVisible(t.element(f.last), alignment: 0.25);
        await t.pumpAndSettle();
      }
      await t.tap(f.last.hitTestable());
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

    Future<void> open() async {
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('家人');
      await hit('家人');
      await openGrantRoute(t);
      await see('临时照护');
    }

    final account = n + 2;
    const key = 'batch-test-session';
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

    await open();
    await see('已接手 · 照护中');
    await hit('喂养记录');
    await see('最近同步');
    await see('豆豆');
    Future<void> enter(String label, String value) async {
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
      await t.ensureVisible(field);
      await t.enterText(field, value);
      await t.pumpAndSettle();
    }

    await hit('奶粉与食品版本');
    await see('登记开封');
    Future<void> pack(String id, String date, {bool other = false}) async {
      await enter('包装编号（每罐唯一）', id);
      await enter('产品名', '星豆');
      await enter('销售地区', other ? '北' : '南');
      await enter('段位（或不分段）', other ? '三段' : '二段');
      await enter('配方版本', other ? '新版' : '原版');
      await enter('批号', other ? 'B' : 'A');
      await enter('包装凭据（标签原文和位置）', '虚构罐底$id');
      await enter('开封日 YYYY-MM-DD', date);
      await hit('登记开封');
    }

    if (first) {
      await hit('登记开封');
      await see('请逐项');
      await pack('甲', '2024-02-30');
      await see('真实日期');
      await pack('甲', '2024-02-29');
      await see('已登记包装');
      await hit('记录 甲 冲调');
      await enter('冲调时间 YYYY-MM-DD HH:mm', '2024-02-28 10:00');
      await enter('实际用量', '12');
      await enter('实际加水（毫升）', '80');
      await hit('保存 甲 冲调');
      await see('不能早于');
      await enter('冲调时间 YYYY-MM-DD HH:mm', '2024-02-29 10:00');
      await enter('实际用量', '12克');
      await hit('保存 甲 冲调');
      await see('须为正数');
      await enter('实际用量', '12');
      repo.drop = true;
      await hit('保存 甲 冲调');
      await see('未确认');
      await hit('重新读取包装');
      await see('保存 甲 冲调');
      await hit('保存 甲 冲调');
      await see('已留存冲调');
      await pack('甲', '2024-03-01', other: true);
      await see('编号已用');
      await pack('乙', '2024-03-01');
      await see('已登记包装');
      await hit('记录 乙 冲调');
      await enter('冲调时间 YYYY-MM-DD HH:mm', '2024-03-01 10:00');
      await enter('实际用量', '2');
      await hit('平勺');
      await enter('实际加水（毫升）', '70');
      await hit('保存 乙 冲调');
      await see('已留存冲调');
      await pack('丙', '2024-03-02', other: true);
      await see('已登记包装');
    }
    await see('丙 · 星豆 · 北 · 三段 · 新版 · 批号 B');
    await see('甲 · 2024-02-29 10:00 · 12克 · 加水 80毫升');
    await see('乙 · 2024-03-01 10:00 · 2平勺 · 加水 70毫升');
    for (final id in ['甲', '乙']) {
      expect(find.text('虚构罐底$id'), findsNothing);
      await hit('查看 $id 包装凭据');
      await see('虚构罐底$id');
    }
    expect(link.leaked, isFalse);
    expect(link.writes, 0);
    expect(link.rows, 0);
    final target = link.target;
    final milk = await repo.authenticated(
      (api, token) => api.milkHistory(FeedScope(target: target), token),
    );
    expect(milk.items, isEmpty);
    Future<FoodBook> read() =>
        repo.foodBook(target, IdentityRepository.sessionRevision.value);
    expect((await read()).rows, hasLength(5));
    if (!first) {
      await repo.signOut();
      await t.pumpAndSettle();
      await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
      await t.pumpAndSettle();
      expect(find.textContaining('虚构罐底'), findsNothing);
      await expectLater(read(), throwsA(isA<ApiFailure>()));
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
