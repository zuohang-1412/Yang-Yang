import 'dart:io';

import 'package:uuid/uuid.dart';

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
  bool lose = false, shorten = false;
  String grant = '';
  PurchaseState? last;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) {
      throw const ApiFailure('network');
    }
    final result = await super.send(method, path, body: body, token: token);
    if (path.endsWith('/delegated')) {
      grant = body!['grantId'] as String;
      if (shorten) {
        result['expiresAt'] = DateTime.now()
            .toUtc()
            .add(const Duration(seconds: 2))
            .toIso8601String();
      }
      last = PurchaseState.fromJson(result);
    }
    if (lose && path.endsWith('/delegated') && body?['action'] == 'record') {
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
  testWidgets('授权限额代买', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);

    const cold = bool.fromEnvironment('READ_BACK');
    final n =
        const int.fromEnvironment('FIXTURE', defaultValue: 0) +
        (Platform.isIOS ? 9821 : 9811);
    final repo = IdentityRepository(ApiClient(link), vault);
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

    Future<void> open(int actor, {bool resume = false}) async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      final c = ProviderContainer(
        overrides: [identityProvider.overrideWithValue(repo)],
      );
      addTearDown(c.dispose);
      if (!resume) await repo.login('1390000$actor', 'fictional-test-$actor');
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await see('按人选择首页');
      await hit('全部待办');
      await hit('准备交班');
      await hit(actor == n ? '授权限额代买' : '查看代买额度');
    }

    Future<void> record(String value) async {
      final f = find.byKey(const ValueKey('purchase-cents'));
      await Scrollable.ensureVisible(t.element(f));
      await t.enterText(f, value);
      await hit('记录代买，越额送复核');
    }

    if (const bool.fromEnvironment('EDGE')) {
      await open(n);
      await hit('确认授权本周代买');
      await see('撤销代买授权');
      await open(n + 2);
      await see('剩余 100.00 元');
      await record('80');
      await see('剩余 20.00 元');
      final grant = link.grant;
      final state = link.last!;
      final api = ApiClient(link);
      final token = (await vault.read(key: IdentityRepository.sessionKey))!;
      PurchaseCommand command({String? week}) => PurchaseCommand(
        grantId: grant,
        requestId: const Uuid().v4(),
        action: 'record',
        authorizationId: state.authorizationId,
        monday: week ?? state.monday,
        cents: 1500,
      );
      final denied = throwsA(
        isA<ApiFailure>().having((e) => e.code, 'code', 'purchase_unavailable'),
      );
      await expectLater(
        api.delegatedPurchase(
          command(
            week: DateTime.parse(state.monday)
                .subtract(const Duration(days: 7))
                .toIso8601String()
                .substring(0, 10),
          ),
          token,
        ),
        denied,
      );
      final other = await api.login(
        PasswordLogin(
          phone: '1390000${n + 3}',
          password: 'fictional-test-${n + 3}',
          device: Platform.operatingSystem,
        ),
      );
      expect(other.profile.nickname, '家人${n + 2}');
      await expectLater(api.delegatedPurchase(command(), other.token), denied);
      final pair = await Future.wait([
        api.delegatedPurchase(command(), token),
        api.delegatedPurchase(command(), token),
      ]);
      expect(
        pair.map((x) => x.status),
        unorderedEquals(['recorded', 'pending']),
      );
      link.shorten = true;
      await see('剩余 5.00 元');
      await see('请重新核实本周代买授权');
      expect(find.textContaining('80.00 元 · 已记录'), findsNothing);
      link.shorten = false;
      await open(n);
      await hit('撤销照护');
      await hit('确认撤销');
      await see('已撤销');
      await expectLater(api.delegatedPurchase(command(), token), denied);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      return;
    }
    if (!cold) {
      await open(n);
      await hit('确认授权本周代买');
      await see('撤销代买授权');
      await open(n + 2);
      await see('剩余 100.00 元');
      link.lose = true;
      await record('80');
      await see('未收到回执');
      expect(find.textContaining('剩余 100.00 元'), findsNothing);
    } else {
      await open(n + 2, resume: true);
      await see('有一笔未确认操作');
      await hit('重试核对');
      await see('剩余 20.00 元');
      expect(find.textContaining('80.00 元 · 已记录'), findsOneWidget);
      await record('20');
      await see('剩余 0.00 元');
      await record('15');
      await see('15.00 元 · 待复核');
      await record('12');
      await see('12.00 元 · 待复核');
      await open(n);
      await hit('拒绝本笔');
      await see('15.00 元 · 已拒绝');
      await hit('批准本笔越额');
      await see('12.00 元 · 已批准');
      await open(n + 2);
      await see('12.00 元 · 已批准');
      await see('15.00 元 · 已拒绝');
      link.offline = true;
      for (
        var i = 0;
        i < 100 && find.textContaining('80.00 元 · 已记录').evaluate().isNotEmpty;
        i++
      ) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('剩余 0.00 元'), findsNothing);
      expect(find.textContaining('80.00 元 · 已记录'), findsNothing);
      link.offline = false;
      await open(n);
      await hit('撤销代买授权');
      await hit('确认授权本周代买');
      await open(n + 2);
      await see('剩余 0.00 元');
      expect(find.textContaining('80.00 元 · 已记录'), findsNothing);
    }
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  });
}
