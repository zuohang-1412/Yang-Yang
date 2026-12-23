import 'accounts.dart';

import 'dart:io';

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
  Map<String, dynamic>? last;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final r = await super.send(method, path, body: body, token: token);
    if (path == '/v1/expenses' && method == 'GET') last = r;
    return r;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('单笔代购授权和遮挡', (t) async {
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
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
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 400));
      final f = find.text(label);
      for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: label);
      await Scrollable.ensureVisible(t.element(f.last), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f.last);
      await t.pumpAndSettle();
    }

    final base = Platform.isAndroid ? '1390014511' : '1390014520';
    final api = ApiClient(link);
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

    Future<void> open(int? account) async {
      if (account != null) {
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await repo.signOut();
        await repo.login('$base$account', testPassword);
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('34.56'), findsNothing);
      link.offline = false;
      await hit('重新连接');
      await hit('待办');
      await hit('登记家庭消费');
    }

    void hidden() {
      for (final v in ['34.56', '78.89', '113.45']) {
        expect(find.textContaining(v), findsNothing);
        expect(find.bySemanticsLabel(RegExp(RegExp.escape(v))), findsNothing);
      }
    }

    const cold = bool.fromEnvironment('COLD');
    if (cold) await open(null);
    final guest = await testSession(api, '${base}2', '家人');
    final name = '家人 · 秧秧 ID ${guest.profile.yangyangId}';
    final grant = '只分享这笔原单金额给 $name';
    final revoke = '撤回分享 · $name';
    Future<void> change(String action) async {
      await see('家庭合计');
      final b = (await repo.authenticated((a, t) => a.expenseBooks(t)))
          .books
          .single;
      final row = b.entries.singleWhere((r) => r.label == '代购');
      final f = find.descendant(
        of: find.byKey(ValueKey((row.author, row.operation))),
        matching: find.text(action),
      );
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
      await see('家庭合计');
    }

    if (cold) {
      await see('代购 · 小禾 · ••••');
      hidden();
      await hit('遮挡金额');
      await see('代购 · 小禾 · 34.56');
      await hit('代购 · 小禾 · 34.56 元');
      await see('原单金额 34.56');
      if (const bool.fromEnvironment('SWITCH')) {
        await hit('遮挡金额');
        await see('原单金额 ••••');
        hidden();
        debugPrint('READY_FOR_SWITCH');
        for (
          var i = 0;
          i < 1200 && find.textContaining('暂无共同账本').evaluate().isEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await see('暂无共同账本');
        hidden();
        await open(0);
        await change(grant);
      }
      await open(0);
      await change(revoke);
      expect((await api.expenseBooks(guest.token)).received, isEmpty);
      await change(grant);
      final family = (await repo.authenticated((a, t) => a.myFamilies(t)))
          .items
          .single;
      await repo.authenticated(
        (a, t) => a.managePartnership(
          PartnershipAction(
            familyId: family.familyId,
            rosterVersion: family.rosterVersion,
            action: 'end',
          ),
          t,
        ),
      );
      await open(2);
      await see('暂无共同账本');
      hidden();
      debugPrint('COLD_REVOKE_END_OK');
      return;
    }
    await open(0);
    await see('家庭合计');
    expect(find.textContaining('只分享这笔原单金额给 家人'), findsNWidgets(4));
    await hit('遮挡金额');
    hidden();
    await hit('遮挡金额');
    await change(grant);
    await see(revoke);
    await open(3);
    await see('暂无共同账本');
    hidden();
    expect(link.last!['received'], isEmpty);
    await open(2);
    await see('代购 · 小禾 · 34.56');
    final raw = link.last!;
    final item = (raw['received'] as List).single as Map;
    expect(item.keys, unorderedEquals(['receipt', 'sender', 'cents']));
    expect(item['cents'], 3456);
    expect(raw, {
      'received': [item],
      'books': [],
      'shares': [],
      'recipients': [],
    });
    await hit('代购 · 小禾 · 34.56 元');
    await see('原单金额 34.56');
    final sender = await testSession(api, '${base}0', '小禾');
    final state = await api.expenseBooks(sender.token);
    final active = state.shares.single;
    Future<void> remoteChange(int step) async {
      await api.shareExpense(
        ShareExpense(
          relation: active.relation,
          author: active.author,
          operation: active.operation,
          member: active.member,
          version: active.version + step,
        ),
        sender.token,
      );
    }

    await remoteChange(1);
    final watch = Stopwatch()..start();
    await see('分享已结束');
    hidden();
    debugPrint('FOREGROUND_REVOKED_MS ${watch.elapsedMilliseconds}');
    await remoteChange(2);
    await hit('刷新账本');
    await see('代购 · 小禾 · 34.56');
    link.offline = true;
    await see('无法核对，已隐藏收到的代购');
    hidden();
    link.offline = false;
    await hit('刷新账本');
    await see('代购 · 小禾 · 34.56');
    await hit('代购 · 小禾 · 34.56 元');
    await see('原单金额 34.56');
    await hit('遮挡金额');
    await see('原单金额 ••••');
    hidden();
    expect((await api.expenseBooks(guest.token)).received.single.cents, 3456);
    debugPrint('MASKED_DETAIL_OK');
  });
}
