import 'package:go_router/go_router.dart';
import 'package:yangyang/features/children/presentation/child_roles_screen.dart';
import 'package:yangyang/features/child_home.dart';
import 'package:yangyang/features/children/presentation/growth_screen.dart';
import 'package:yangyang/api/client.g.dart' hide Archive;
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('亲子共读选卡、实做和冷启', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = ReadingTransport();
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
    Future<void> tap(Finder f, String label) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      await t.pump(const Duration(milliseconds: 400));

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

    Future<void> hit(String label) => tap(find.text(label), label);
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

    const restore = bool.fromEnvironment('READ_BACK');
    const phone = String.fromEnvironment('PHONE');
    const pass = String.fromEnvironment('FIXTURE_PASSWORD');
    expect(Uri.parse(Transport.origin).host, '127.0.0.1');
    expect(const bool.fromEnvironment('ISOLATED_HEALTH_SIMULATOR'), isTrue);
    if (restore) {
      expect(await repo.restore(), isNotNull);
    } else {
      await repo.login(phone, pass);
    }
    final owner = (await repo.diaryOwner())!;
    final revision = IdentityRepository.sessionRevision.value;
    if (!restore) {
      final rows = await repo.homeChoices(owner, revision, settings: true);
      final child = rows.keys.singleWhere((k) => k.label.contains('豆豆'));
      await repo.homeChoice(
        owner,
        revision,
        child,
        active: () => true,
        expected: rows[child]!,
        choose: HomeEntry.reading,
      );
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ChildHome(repo, owner, mode: ChildHomeMode.pinned),
              ),
            ),
          ),
        ),
      );
      await hit('阅读');
      await see('亲子共读');
      expect(find.textContaining('弟弟'), findsNothing);
      await hit('亲子共读');
      await hit('猜猜下一页');
      await see('豆豆');
      await hit('跳过');
      expect(link.posts, 0);
      await t.pumpWidget(const SizedBox());
    }
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const ChildRolesScreen()),
        GoRoute(path: '/growth', builder: (_, _) => const GrowthScreen()),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await hit('本家成长代记');
    await hit('豆豆');
    await see('亲子共读');
    Future<void> choose() async {
      await hit('亲子共读');
      await hit('猜猜下一页');
      await see('材料：一本孩子喜欢的绘本');
      await see('你猜下一页会发生什么？');
    }

    Future<void> finish(String quote) async {
      await choose();
      await hit('共读结束');
      if (quote.isNotEmpty) await t.enterText(find.byType(TextField), quote);
      await hit('保存这次共读');
    }

    if (!restore) {
      await choose();
      await hit('跳过');
      expect(link.posts, 0);
      await hit('弟弟');
      await hit('豆豆');
      expect(find.textContaining('猜猜下一页'), findsNothing);
      await finish('');
      await see('参与孩子：豆豆');
      await finish('小熊在找家');
      await see('孩子说「小熊在找家」');
      expect(link.posts, 2);
    }
    await see('说话人：豆豆 · 记录人：我');
    expect(find.textContaining('猜猜下一页'), findsNWidgets(2));
    if (restore) {
      await hit('弟弟');
      await see('亲子共读');
      expect(find.textContaining('小熊在找家'), findsNothing);
      // 隔离服务夹具在该请求到达、业务核验之前结束弟弟的代管。
      await finish('撤权测试');
      await see('代管权已变化');
      await hit('豆豆');
      await see('小熊在找家');
      await choose();
      await repo.signOut();
      await repo.login(
        const String.fromEnvironment('OTHER_PHONE'),
        const String.fromEnvironment('OTHER_PASSWORD'),
      );
      await t.pumpAndSettle();
      await see('账号已变化');
      expect(find.textContaining('小熊在找家'), findsNothing);
      expect(find.textContaining('猜猜下一页'), findsNothing);
      expect(
        (await repo.authenticated((api, t) => api.myGrowth(t))).items,
        isEmpty,
      );
    }
    await t.pumpWidget(const SizedBox());
  });
}

class ReadingTransport extends Transport {
  int posts = 0;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (path == '/v1/growth/reading') {
      posts++;
      expectSync(
        await super.send(method, path, body: body, token: token),
        result,
      );
    }
    return result;
  }
}
