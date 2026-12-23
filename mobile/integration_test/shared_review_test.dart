import 'package:uuid/uuid.dart';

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
  bool offline = false, lose = false;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final result = await super.send(method, path, body: body, token: token);
    if (lose && path.endsWith('/review') && method == 'POST') {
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
  testWidgets('共同事项核对', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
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
      debugPrint("tap $label");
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

    const base = String.fromEnvironment('PAIR', defaultValue: '139001498');
    const round = int.fromEnvironment('ROUND');
    final a = '${base}11', b = '${base}12';
    if (round == 0) await testAccount(repo, a, '小禾');
    if (round == 1) await testAccount(repo, b, '阿远');
    final api = ApiClient(link);

    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    if (round == 0 && (await board()).people.isEmpty) {
      final peer = await testSession(api, b, '阿远');
      final invite = await api.invitePartner(
        PartnerRequest(
          yangyangId: owner,
          requestId: const Uuid().v4(),
          intent: 'new_family',
        ),
        peer.token,
      );
      await repo.authenticated(
        (api, t) => api.acceptPartner(
          InvitationAction(invitationId: invite.invitationId),
          t,
        ),
      );
    }

    Future<SharedReview> read() =>
        repo.authenticated((api, t) => api.sharedReview(t));
    if (round == 0) {
      final g = (await read()).groups.single;
      final book = (await repo.authenticated((api, t) => api.expenseBooks(t)))
          .books
          .single;
      final rel = g.relation;
      String uid() => const Uuid().v4();
      final ticket = ExpenseInput(
        label: '教材',
        cents: 12000,
        relation: rel,
        operation: uid(),
        author: book.owner,
        ownPaid: 12000,
        peerPaid: 0,
        beneficiary: 'both',
        uses: const [ExpenseUse(label: '学习', cents: 12000)],
      );
      await repo.authenticated((api, t) => api.recordExpense(ticket, t));
      await repo.authenticated(
        (api, t) => api.recordSplit(
          SplitInput(
            author: book.owner,
            operation: uid(),
            relation: rel,
            originalAuthor: book.owner,
            originalOperation: ticket.operation,
            linked: false,
            net: 12000,
            ownReturned: 0,
            mode: 'amount',
            first: 7000,
            second: 5000,
            tailFirst: true,
            firstShare: 7000,
            secondShare: 5000,
          ),
          t,
        ),
      );
      final ref = (await board()).people.single.ref;
      await repo.authenticated(
        (api, t) => api.sendTodo(
          SendTodo(todo: uid(), recipient: ref, title: '领教材'),
          t,
        ),
      );
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('待办');
    await hit('核对共同账与未完事项');
    await see('领教材');
    expect(find.textContaining('待收 50.00'), findsNothing);
    await hit('显示共同账明细');
    await see('待收 50.00');
    if (round == 0) {
      await see('解除前预览');
      await hit('登记课次快照');
      await t.enterText(find.byType(TextField).last, '8');
      await hit('确认登记');
      await see('8 次');
      final family = (await read()).groups.single.family;
      await repo.authenticated(
        (api, t) => api.managePartnership(
          PartnershipAction(familyId: family, rosterVersion: 1, action: 'end'),
          t,
        ),
      );
      await hit('刷新核对');
      await see('已解除');
      link.lose = true;
      await hit('请对方接手');
      await see('未能确认结果');
      await hit('刷新核对');
      await see('等待接手确认');
    } else if (round == 1) {
      await see('未登记');
      await hit('自己保留');
      await see('本人保留');
      await hit('取消我的安排');
      await see('已取消');
      final group = (await read()).groups.single;
      final row = group.items.singleWhere((r) => r.received);
      final stale = SharedDecision(
        relation: group.relation,
        item: row.item,
        action: 'accept',
        revision: row.revision,
      );
      Future<SharedReview> replay() =>
          repo.authenticated((api, t) => api.decideReview(stale, t));
      link.offline = true;
      await expectLater(
        replay(),
        throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 'network')),
      );
      link.offline = false;
      await hit('拒绝接手');
      await see('已取消');
      final sender = await testSession(api, a, '小禾');
      final original = (await api.sharedReview(sender.token))
          .groups
          .single
          .items
          .single;
      expect(original.state, 'rejected');
      await api.decideReview(
        SharedDecision(
          relation: group.relation,
          item: original.item,
          revision: original.revision,
          action: 'offer',
        ),
        sender.token,
      );
      await expectLater(
        replay(),
        throwsA(
          isA<ApiFailure>().having((e) => e.code, 'code', 'review_changed'),
        ),
      );
      await hit('刷新核对');
      await hit('确认接手');
      await see('我已接手');
      await hit('完成接手事项');
      await see('接手人已完成');
      await see('待收 50.00');
    } else {
      await see('接手人已完成');
      await see(round == 2 ? '8 次' : '未登记');
      link.offline = true;
      await hit('刷新核对');
      await see('未能确认结果');
      expect(find.textContaining('领教材'), findsNothing);
      link.offline = false;
      await hit('刷新核对');
      await see('接手人已完成');
      await repo.signOut();
      await t.pumpAndSettle();
      expect(find.textContaining('领教材'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await testAccount(repo, '$base${round + 13}', '新用户');
      expect((await read()).groups, isEmpty);
    }
    debugPrint('REVIEW_OK round=$round android=${Platform.isAndroid}');
  });
}
