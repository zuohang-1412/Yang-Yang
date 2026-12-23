import 'accounts.dart';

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
  bool offline = false, lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final r = await super.send(method, path, body: body, token: token);
    if (lose && method == 'POST' && path == '/v1/expenses/reviews') {
      lose = false;
      throw const ApiFailure('network');
    }
    return r;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('双端核对疑似重复', (t) async {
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

    final owner = await repo.diaryOwner();
    final cold = owner != null && await repo.pendingReview(owner) != null;
    final he = Platform.isAndroid;
    if (!cold) {
      final user = await testAccount(
        repo,
        he ? '13900011461' : '13900011462',
        he ? '小禾' : '阿远',
      );
      {
        final api = ApiClient(link);
        final peer = await testSession(
          api,
          he ? '13900011463' : '13900011464',
          he ? '阿远' : '小禾',
        );
        if ((await api.expenseBooks(peer.token)).books.isEmpty) {
          await api.invitePartner(
            PartnerRequest(
              yangyangId: user.profile.yangyangId,
              requestId: const Uuid().v4(),
              intent: 'new_family',
            ),
            peer.token,
          );
          await repo.authenticated((api, token) async {
            final invite = (await api.myInvitations(token)).items.single;
            await api.acceptPartner(
              InvitationAction(invitationId: invite.invitationId),
              token,
            );
          });
        }
        final book = (await api.expenseBooks(peer.token)).books.single;
        if (book.entries.isEmpty) {
          await api.recordExpense(
            ExpenseInput(
              author: book.owner,
              operation: const Uuid().v4(),
              relation: book.relation,
              label: '车票',
              cents: 16800,
              ownPaid: 0,
              peerPaid: 16800,
              beneficiary: 'both',
              uses: const [ExpenseUse(label: '旅行', cents: 16800)],
            ),
            peer.token,
          );
        }
      }
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('车票'), findsNothing);
    link.offline = false;
    await hit('重新连接');
    await hit('待办');
    await hit('登记家庭消费');
    Future<void> see(String text) async {
      final f = find.textContaining(text);
      for (var i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(f, findsWidgets, reason: text);
    }

    Future<void> enter(String key, String value) async {
      final f = find.byKey(ValueKey(key));
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    await see('家庭合计');
    if (!cold) {
      await see('家庭合计 168.00');
      await enter('消费名称', '车票');
      await enter('总额', '168');
      await enter(he ? '我（小禾）实付' : '我（阿远）实付', '168');
      await enter('用途', '旅行');
      await hit('确认记账');
      await see('家庭合计 336.00');
      await see('我记录的');
      await see('对方记录的');
      link.lose = he;
      link.offline = !he;
      await hit(he ? '确认同一笔并关联' : '两次购买，分别保留');
      await see('待核对 · 我的原单');
      await t.pump(const Duration(seconds: 1));
      debugPrint('REVIEW pending android=$he');
      return;
    }
    await hit(he ? '重试关联' : '重试分别保留');
    await see(he ? '家庭合计 168.00' : '家庭合计 336.00');
    await see(he ? '同一笔已关联' : '两次购买已分别保留');
    expect(find.textContaining('疑似重复'), findsNothing);
    await hit('刷新账本');
    await see(he ? '同一笔已关联' : '两次购买已分别保留');
    expect(find.textContaining('原单 '), findsNWidgets(2));
    debugPrint('REVIEW verified android=$he');
  });
}
