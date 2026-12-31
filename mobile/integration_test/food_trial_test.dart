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
  bool offline = false, loseReceipt = false;
  String target = '';
  final receipts = <Map<String, dynamic>>[];
  final requests = <String>[];
  int blocked = 0, writes = 0, rows = -1;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/feed-record')) writes++;
    if (offline) {
      blocked++;
      throw const ApiFailure('network');
    }
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/feed-history')) {
      target = body!['target'] as String;
      rows = (result['items'] as List).length;
    }
    if (path.endsWith('/feed-record')) {
      receipts.add(result);
      requests.add(body!['requestId'] as String);
    }
    if (loseReceipt && path.endsWith('/feed-record')) {
      loseReceipt = false;
      offline = true;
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
  testWidgets('外婆记录辅食', (t) async {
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
      if (label == '辅食食谱') {
        final list = t.state<ScrollableState>(find.byType(Scrollable).first);
        list.position.jumpTo(0);
        await t.pumpAndSettle();
      }
      if (label == '暂存喂养草稿' || label == '确认保存本次喂养') {
        await t.scrollUntilVisible(
          f,
          200,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 12,
        );
      }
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
    const key = 'food-test-session';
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

    await hit('辅食食谱');
    await hit('7–9个月');
    await hit('压碎');
    await enter('筛选食材（可留空）', '西兰花');
    await see('没有符合条件');
    await hit('辅食食谱');
    await hit('辅食食谱');
    expect(find.text('西兰花'), findsOneWidget);
    await see('没有符合条件');
    await enter('筛选食材（可留空）', '胡萝卜');
    await hit('压碎胡萝卜');
    expect(find.byType(SelectableText), findsWidgets);
    bool marked(String label) =>
        t.widget<FilterChip>(find.widgetWithText(FilterChip, label)).selected;
    if (first) {
      await hit('收藏');
      await hit('已备餐');
    }
    expect(marked('收藏'), isTrue);
    expect(marked('已备餐'), isTrue);
    expect(link.writes, 0);
    await hit('辅食食谱');
    if (first) {
      expect(link.rows, 0);
      await hit('克');
      await hit('辅食尝试');
      await enter('辅食名称', '清空再切换');
      await enter('辅食名称', '');
      await hit('辅食尝试');
      await hit('辅食尝试');
      await enter('辅食名称', '南瓜粥');

      await enter('实际吃下的量', '26');
      await enter('一句观察', '西兰花换成南瓜，吃了两口。');
      await hit('确认保存本次喂养');
      await see('请填写辅食名称');
      await enter('食材', '南瓜、大米');
      await hit('辅食食谱');
      await hit('清空食谱筛选');
      await hit('西兰花泥');
      await hit('辅食食谱');
      expect(find.text('南瓜粥'), findsOneWidget);
      link.offline = true;
      await hit('暂存喂养草稿');
      await see('仅存本机');
      expect(link.writes, 0);
      link.offline = false;
      link.loseReceipt = true;
      await hit('确认保存本次喂养');
      for (var i = 0; i < 80 && link.loseReceipt; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(link.loseReceipt, isFalse);
      await t.pumpAndSettle();
      link.offline = false;
      expect(link.writes, 1);
      await hit('确认保存本次喂养');
      for (var i = 0; i < 60 && link.writes < 2; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(link.writes, 2);
      for (var i = 0; i < 80 && link.receipts.length < 2; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(link.receipts, hasLength(2));
      expect(link.requests.toSet(), hasLength(1));
      expect(link.receipts.last['items'], hasLength(1));
      expect(link.receipts.last['conflict'], '');
      expect(link.receipts.last, link.receipts.first);
      await t.pumpAndSettle();
    }
    await t.scrollUntilVisible(
      find.text('查辅食'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 10,
    );
    await hit('查辅食');
    await enter('搜索辅食、食材或观察', '南瓜');
    await see('进食次数 · 1');
    await see('记录人 · 家人$account');
    await see('西兰花换成南瓜，吃了两口。');
    await see('26.0 克');
    await enter('搜索辅食、食材或观察', '西兰花');
    await see('进食次数 · 1');
    await hit('仅查实际食材全名');
    await see('进食次数 · 0');
    await enter('搜索辅食、食材或观察', '大米');
    await see('进食次数 · 1');
    await enter('搜索辅食、食材或观察', '苹果');
    await see('进食次数 · 0');
    expect(find.textContaining('西兰花换成'), findsNothing);
    if (!first) {
      await enter('搜索辅食、食材或观察', '大米');
      await see('西兰花换成南瓜，吃了两口。');
      final target = link.target;
      expect(target, isNotEmpty);
      Future<Set<String>> marks(String id) =>
          repo.recipeMarks(id, IdentityRepository.sessionRevision.value);
      expect(await marks(target), hasLength(2));
      expect(await marks('fictional-other-target'), isEmpty);
      await repo.signOut();
      await t.pumpAndSettle();
      await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
      await t.pumpAndSettle();
      expect(find.text('全部喂养'), findsNothing);
      expect(find.text('辅食食谱'), findsNothing);
      expect(await marks(target), isEmpty);
      expect(find.textContaining('西兰花换成'), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
}
