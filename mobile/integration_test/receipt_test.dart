import 'package:uuid/uuid.dart';
import 'package:yangyang/features/diary_store.dart';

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
  bool? lose;
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    final data = await super.send(method, path, body: body, token: token);
    if (lose != null &&
        path.endsWith('/purchase/receive') &&
        body?['applied'] == lose) {
      debugPrint("RECEIPT lost applied=${body!['applied']}");
      throw const ApiFailure('network');
    }
    return data;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('双端收货关联付款', (t) async {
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

    const comparison = int.fromEnvironment('RECEIPT_CASE');
    final sender = Platform.isAndroid;
    if (comparison > 0) {
      if (await repo.diaryOwner() != null) await repo.signOut();
      final phone = 13900550000 + comparison * 10 + (sender ? 0 : 2);
      await testAccount(repo, '$phone', '阿远');
      await prepareComparison(repo, ApiClient(link), '${phone + 1}');
    }
    const a = '13900149111', b = '13900149112';
    final cold = await repo.diaryOwner() != null;
    if (!cold) await testAccount(repo, sender ? a : b, sender ? '小禾' : '阿远');
    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    if (!cold && sender && (await board()).people.isEmpty) {
      final api = ApiClient(link);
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
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    link.offline = false;
    await hit('重新连接');
    await hit('待办');
    Future<void> type(String key, String value) async {
      final f = find.byKey(ValueKey(key));
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

    Future<ExpenseBook> book() async =>
        (await repo.authenticated((api, t) => api.expenseBooks(t)))
            .books
            .single;
    if (comparison > 0) {
      await hit('登记家庭消费');
      await see('家庭合计 72.00');
      await see('我记录的');
      await see('对方记录的');
      await hit(sender ? '确认同一笔并关联' : '两次购买，分别保留');
      await see(sender ? '同一笔已关联' : '两次购买已分别保留');
      await see(sender ? '家庭合计 36.00' : '家庭合计 72.00');
      await hit('登记家庭消费');
      await hit('家庭日程与指派');
      await hit('开启本次指派同步');
      await hit('已购 · 采购 · 洗衣液');
      await see('数量或实付不同');
      await hit('核对收货与原账单');
      if (!sender) await hit('确有两次购买，分别收货');
      await hit("${sender ? '确认同一笔，' : ''}按发起人记录收 2 件 · ¥36.00");
      await hit('小禾 · 洗衣液 · ¥36.00');
      await hit('洗衣液 · 阳台 · 1 瓶');
      await type('receiptExpiry', '2035-01-01');
      await hit('确认关联并入库');
      if (!sender) {
        await see('收货处理中');
        await hit('按负责人记录收 3 件 · ¥36.00');
        await hit('阿远 · 洗衣液 · ¥36.00');
        await hit('洗衣液 · 阳台 · 3 瓶');
        await hit('确认关联并入库');
      }
      await see('采购完成');
      final s = (await localInventory(owner, () async => true)).items.single;
      expect(s['quantity'], sender ? 3 : 6);
      expect(s['batches'], hasLength(sender ? 1 : 2));
      expect((await book()).entries, hasLength(2));
      debugPrint('RECEIPT comparison same=$sender quantity=${s['quantity']}');
      return;
    }
    if (sender && (await book()).entries.isEmpty) {
      await hit('登记家庭消费');
      await see('家庭合计');
      await type('消费名称', '洗衣液');
      await type('总额', '36');
      await type('我（小禾）实付', '36');
      await type('用途', '日用品');
      await hit('确认记账');
      await see('家庭合计 36.00');
      debugPrint('RECEIPT paid 36');
      return;
    }
    await hit('家庭日程与指派');
    await hit('开启本次指派同步');
    await see('刷新指派');
    if (sender && (await board()).items.isEmpty) {
      await hit('按位置找物品');
      await see('登记物品');
      for (final (i, v) in ['洗衣液', '私人柜', '1', '瓶'].indexed) {
        await type('item$i', v);
      }
      await hit('登记物品');
      await see('洗衣液');
      await hit('洗衣液');
      await type('floor', '3');
      await hit('保存下限');
      await see('建议补 2 瓶');
      expect(find.textContaining('本机补货建议'), findsOneWidget);
      final peer = (await board()).people.single;
      await hit('选择 ${peer.name}');
      expect((await board()).items, isEmpty);
      await hit('确认邀请采购');
      await see('已加入采购单');
      await hit('加入同一采购单');
      await hit('关闭提醒（保留采购单）');
      final row = (await board()).items.single;
      expect(row.title, '采购 · 洗衣液 × 2 瓶');
      debugPrint('R01 invited ${row.requestId}');
      return;
    }

    final live = (await board()).items.single;
    Future<List<Map<String, dynamic>>> stock() async => (await localInventory(
      owner,
      () async => await repo.diaryOwner() == owner,
    )).items;
    if (!sender && !live.accepted) {
      await hit('接受并加入采购单');
      await see('待买 · 采购');
      await hit('按位置找物品');
      await see('登记物品');
      for (final (i, v) in ['洗衣液', '阳台', '1', '瓶'].indexed) {
        await type('item$i', v);
      }
      await hit('登记物品');
      await see('阳台');
      debugPrint('RECEIPT accepted and stocked one');
      return;
    }
    if (sender && live.senderMs == 0) {
      await type('paid', '36');
      await hit('标记已购');
      await see('已购 · 采购');
      debugPrint('RECEIPT marked');
      return;
    }
    expect((await book()).entries.single.cents, 3600);
    await hit('已购 · 采购 · 洗衣液 × 2 瓶');
    await hit('核对收货与原账单');
    final saved = await stockReceipt(owner, () async => true, live.requestId);
    final q = (await stock()).single['quantity'];
    if (!sender && saved == null && q == 1) {
      await hit('按发起人记录收 2 件 · ¥36.00');
      await hit('小禾 · 洗衣液 · ¥36.00');
      await hit('洗衣液 · 阳台 · 1 瓶');
      await type('receiptExpiry', '2035-01-01');
      link.lose = false;
      await hit('确认关联并入库');
      await see('请重新核对权限');
      expect((await stock()).single['quantity'], 1);
      return;
    }
    if (saved != null) {
      link.lose = q == 1 ? true : null;
      await hit('继续上次收货');
      if (q == 1) {
        await see('请重新核对权限');
        expect((await stock()).single['quantity'], 3);
        debugPrint('RECEIPT lost ack retry');
        return;
      }
    }
    await see('采购完成');
    await see('已关联 小禾 · 洗衣液');
    final ledger = await book();
    final budget = await repo.authenticated(
      (api, t) => api.categoryBudget(
        BudgetAction(
          author: ledger.owner,
          relation: ledger.relation,
          operation: const Uuid().v4(),
          month: ledger.entries.single.month,
          category: '日用品',
          action: 'view',
          label: '',
          cents: 0,
          target: ledger.relation,
          creator: ledger.owner,
        ),
        t,
      ),
    );
    expect(budget.spent, 3600);
    final s = (await stock()).single;
    expect(s['quantity'], sender ? 1 : 3);
    if (!sender) {
      final batch = (s['batches'] as List).single;
      expect(batch['original'], ledger.entries.single.operation);
      expect(batch['quantity'], 2);
      expect(batch['cents'], 1800);
    }
    expect((await book()).entries.single.cents, 3600);
    debugPrint(
      'RECEIPT complete sender=$sender quantity=${s['quantity']} cash=3600',
    );
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await repo.signOut();
    await testAccount(repo, sender ? '13900149113' : '13900149114', '小树');
    final other = (await repo.diaryOwner())!;
    expect((await board()).items, isEmpty);
    expect((await localInventory(other, () async => true)).items, isEmpty);
    expect(await stockReceipt(other, () async => true, live.requestId), isNull);
  });
}

// Seed the two post-reconnect marks and original bills. The decision is made in the app.
Future<void> prepareComparison(
  IdentityRepository repo,
  ApiClient api,
  String phone,
) async {
  String id() => const Uuid().v4();
  final owner = (await repo.diaryOwner())!;
  final peer = await testSession(api, phone, '小禾');
  final invite = await api.invitePartner(
    PartnerRequest(yangyangId: owner, requestId: id(), intent: 'new_family'),
    peer.token,
  );
  await repo.authenticated(
    (a, t) =>
        a.acceptPartner(InvitationAction(invitationId: invite.invitationId), t),
  );
  final member = (await api.todoBoard(peer.token)).people.single;
  final row = (await api.sendTodo(
    SendTodo(planned: 2, todo: id(), recipient: member.ref, title: '采购 · 洗衣液'),
    peer.token,
  )).items.single;
  await repo.authenticated(
    (a, t) =>
        a.joinPurchase(JoinPurchase(local: id(), requestId: row.requestId), t),
  );
  final op = id();
  Future<void> buy(String t, int n) async {
    final book = (await api.expenseBooks(t)).books.single;
    await api.recordExpense(
      ExpenseInput(
        label: '洗衣液',
        cents: 3600,
        month: 202612,
        relation: book.relation,
        operation: op,
        author: book.owner,
        ownPaid: 3600,
        peerPaid: 0,
        beneficiary: 'both',
        uses: const [ExpenseUse(label: '日用品', cents: 3600)],
      ),
      t,
    );
    await api.completeTodo(
      CompleteTodo(
        revision: 0,
        requestId: row.requestId,
        count: n,
        paid: 3601,
        operatedMs: 1700000000000 + n,
      ),
      t,
    );
  }

  await buy(peer.token, 2);
  await repo.authenticated((a, t) => buy(t, 3));
  await localInventory(
    owner,
    () async => true,
    add: {
      'id': id(),
      'name': '洗衣液',
      'quantity': 1,
      'unit': '瓶',
      'location': '阳台',
      'photo': null,
    },
  );
}
