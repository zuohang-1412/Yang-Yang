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
    if (lose && method == 'POST' && path == '/v1/expenses/splits') {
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
  testWidgets('双端核对分摊', (t) async {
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
    final cold = owner != null && await repo.pendingSplit(owner) != null;
    final he = Platform.isAndroid;
    if (!cold) {
      final user = await testAccount(
        repo,
        he ? '13900011581' : '13900011582',
        '阿远',
      );
      {
        final api = ApiClient(link);
        final peer = await testSession(
          api,
          he ? '13900011583' : '13900011584',
          '小禾',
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
              cents: 12000,
              ownPaid: 12000,
              peerPaid: 0,
              beneficiary: 'both',
              uses: const [ExpenseUse(label: '旅行', cents: 12000)],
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
      await hit('AA 分摊');
      await see('采用 小禾 记录的原单');
      String visible(String key) =>
          t.widget<TextField>(find.byKey(ValueKey(key))).controller?.text ??
          t
              .widget<EditableText>(
                find.descendant(
                  of: find.byKey(ValueKey(key)),
                  matching: find.byType(EditableText),
                ),
              )
              .controller
              .text;
      bool enabled() =>
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '确认分摊'))
              .onPressed !=
          null;
      await hit('比例');
      await enter('ratioA', '7');
      await enter('ratioB', '5');
      await hit('AA 分摊');
      expect(find.byKey(const ValueKey('ratioA')), findsNothing);
      await hit('AA 分摊');
      await hit('比例');
      expect(visible('ratioA'), '7');
      expect(visible('ratioB'), '5');
      expect(enabled(), isTrue);
      await hit('金额');
      expect(visible('amountA'), isEmpty);
      expect(visible('amountB'), isEmpty);
      expect(enabled(), isFalse);
      if (he) {
        await enter('amountA', '70');
        await enter('amountB', '49');
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '确认分摊'))
              .onPressed,
          isNull,
        );
        await enter('amountB', '50');
      } else {
        await hit('份数');
        await enter('unitsA', '7');
        await enter('unitsB', '5');
      }
      await see('阿远待还 50.00 元');
      link.lose = he;
      link.offline = !he;
      await hit('确认分摊');
      await see('分摊待核对');
      debugPrint('SPLIT pending android=$he');
      return;
    }
    await hit('重试分摊');
    await see('AA 已确认');
    await see('家庭合计 120.00');
    await see('阿远待还 50.00 元');
    await hit('刷新账本');
    await see('小禾待收 50.00 元');
    debugPrint('SPLIT verified android=$he');
  });
}
