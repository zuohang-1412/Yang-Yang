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
    if (lose && method == 'POST' && path == '/v1/expenses/settlements') {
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
  testWidgets('双方结清垫款', (t) async {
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
      final f = const ['金额', '份数', '比例'].contains(label)
          ? find.widgetWithText(ChoiceChip, label)
          : find.text(label);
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
    final cold = owner != null && await repo.pendingSettlement(owner) != null;
    final he = Platform.isAndroid;
    if (!cold && owner == null) {
      final user = await testAccount(
        repo,
        he ? '13900011681' : '13900011683',
        he ? '阿远' : '小禾',
      );
      if (he) {
        final api = ApiClient(link);
        final peer = await testSession(api, '13900011683', '小禾');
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
          final ticket = await api.recordExpense(
            ExpenseInput(
              author: book.owner,
              operation: const Uuid().v4(),
              relation: book.relation,
              label: '车票',
              cents: 12000,
              ownPaid: 12000,
              peerPaid: 0,
              beneficiary: 'both',
              uses: const [ExpenseUse(label: '旅行', cents: 12000)],
            ),
            peer.token,
          );
          await api.recordSplit(
            SplitInput(
              author: book.owner,
              operation: const Uuid().v4(),
              relation: book.relation,
              originalAuthor: book.owner,
              originalOperation: ticket.operation,
              linked: false,
              net: 12000,
              ownReturned: 0,
              mode: "amount",
              first: 7000,
              second: 5000,
              tailFirst: true,
              firstShare: 7000,
              secondShare: 5000,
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

    await see('家庭合计');
    final book = await repo.authenticated(
      (api, token) async => (await api.expenseBooks(token)).books.single,
    );
    if (book.refunds.isNotEmpty) {
      await see('家庭合计 0.00');
      await see('小禾待还 50.00 元');
      await see('待确认收款');
      await hit('确认已收 50.00 元');
      await see('双方待结 0.00 元');
      await see('阿远已还 50.00 元');
      await see('小禾已还 50.00 元');
      await see('家庭合计 0.00');
      debugPrint('reversal settled');
      return;
    }
    await see('家庭合计 120.00');
    if (owner == null) {
      await see('阿远待还 50.00 元');
      if (!he) await see('待确认收款');
      link.lose = he;
      link.offline = !he;
      await hit(he ? '确认已还 50.00 元' : '确认已收 50.00 元');
      await see('结清待核对');
    } else {
      if (cold) await hit('重试结清');
      await hit('刷新账本');
      await see('家庭合计 120.00');
      if (he && cold) {
        await see('待确认收款');
        await see('小禾待收 50.00 元');
      } else {
        await see('双方待结 0.00 元');
        await see('阿远已还 50.00 元');
        if (!he && !cold) {
          final r = book.entries.single;
          await repo.authenticated(
            (api, t) => api.recordRefund(
              RefundInput(
                author: book.owner,
                relation: book.relation,
                operation: const Uuid().v4(),
                originalAuthor: r.author,
                originalOperation: r.operation,
                cents: 12000,
              ),
              t,
            ),
          );
          await hit('刷新账本');
          await see('小禾应返还 50.00 元');
          await hit('核对全退后差额');
          await see('小禾待还 50.00 元');
          await hit('确认已还 50.00 元');
          await see('待确认收款');
          await see('家庭合计 0.00');
          debugPrint('reversal pending');
        }
      }
    }
    debugPrint('settlement android=$he cold=$cold initial=${owner == null}');
  });
}
