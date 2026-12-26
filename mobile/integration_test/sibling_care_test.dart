import 'package:yangyang/features/family/presentation/elder_family_card.dart';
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
  testWidgets('午睡离线切换与原授权冷启补交', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = SiblingTransport();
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
    final home = await repo.authenticated(
      (api, k) async => (await api.myElderFamilies(k)).items.single,
    );
    final grant = await repo.authenticated(
      (api, k) async => (await api.careGrants(k)).items.single,
    );
    String option(String kid) =>
        '$kid · 邀请尾号 ${home.ties.singleWhere((e) => e.childName == kid).invitationTail}';
    Future<SleepDraft?> saved() => repo.sleepDraft(
      grant.grantId,
      IdentityRepository.sessionRevision.value,
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: ElderFamilyCard(home: home)),
          ),
        ),
      ),
    );
    await hit('切换孩子 · 午睡照护');
    if (!restore) {
      await hit(option('豆豆'));
      await see('记午睡');
      link.offline = true;
      await hit('记午睡');
      await hit('暂存现在入睡');
      await see('已暂存本机');
      expect((await saved())!.request.target, grant.grantId);
      await hit('返回');
      await see('有未提交草稿');
      await hit(option('弟弟'));
      await see('尚未核实');
      expect(find.text('记午睡'), findsNothing);
      expect(
        find.textContaining('豆豆 · ${grant.invitationTail} 有未提交草稿'),
        findsOneWidget,
      );
    } else {
      final pending = (await saved())!;
      await hit(option('弟弟'));
      await see('未获午睡照护授权');
      expect(find.text('记午睡'), findsNothing);
      expect(find.textContaining('暂无已结束记录'), findsNothing);
      await see('有未提交草稿');
      await hit(option('豆豆'));
      await hit('记午睡');
      await see('待核验草稿');
      expect(link.posts, 0);
      link.drop = true;
      await hit('按原时间重试');
      await see('本机草稿待核验');
      await hit('重新核权');
      await hit('按原时间重试');
      await see('已记录入睡');
      expect(link.posts, 2);
      expect(link.ids, {pending.requestId});
      expect(await saved(), isNull);
      await hit('记录醒来');
      for (
        var i = 0;
        i < 100 &&
            find.text('已记录醒来').evaluate().isEmpty &&
            find.textContaining('记录时间不在允许范围').evaluate().isEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      if (find.textContaining('记录时间不在允许范围').evaluate().isNotEmpty) {
        final wake = (await saved())!;
        expect(wake.request.target, grant.grantId);
        expect(wake.sleepId, isNotNull);
        await t.pump(const Duration(seconds: 1));
        await hit('重新核权');
        await hit('按原时间重试');
      }
      expect(link.wakes.length, 1);
      await see('已记录醒来');
      await hit('返回');
      await see('分钟');
      await hit(option('弟弟'));
      await see('未获午睡照护授权');
      expect(find.textContaining('分钟'), findsNothing);
      expect(find.text('记午睡'), findsNothing);
      await repo.signOut();
      await repo.login(
        const String.fromEnvironment('OTHER_PHONE'),
        const String.fromEnvironment('OTHER_PASSWORD'),
      );
      expect(await saved(), isNull);
      await t.pumpAndSettle();
      expect(find.textContaining('当前 ·'), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
  });
}

class SiblingTransport extends Transport {
  bool offline = false, drop = false;
  int posts = 0;
  final ids = <String>{};
  final wakes = <(String, String, String)>{};
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (path == '/v1/sleep-end') {
      wakes.add((
        body!['target'] as String,
        body['requestId'] as String,
        body['occurred'] as String,
      ));
    }
    final result = await super
        .send(method, path, body: body, token: token)
        .catchError((Object e) {
          if (e is ApiFailure) debugPrint('$path rejected: ${e.code}');
          throw e;
        });
    if (path == '/v1/sleep-start') {
      posts++;
      ids.add(body!['requestId'] as String);
      if (drop) {
        drop = false;
        throw const ApiFailure('network');
      }
    }
    return result;
  }
}
