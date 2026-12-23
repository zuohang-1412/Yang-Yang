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
    if (lose && method == 'POST' && path == '/v1/expenses') {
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
  testWidgets('双端共同账本', (t) async {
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

    const marker = 'expense.138.final';
    final cold = await vault.read(key: marker) != null;
    final he = Platform.isAndroid;
    if (!cold) {
      final user = await testAccount(
        repo,
        he ? '13900011221' : '13900011222',
        he ? '小禾' : '阿远',
      );
      if (he) {
        final api = ApiClient(link);
        final peer = await testSession(api, '13900011222', '阿远');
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
      await enter('消费名称', he ? '车票' : '出游');
      await enter('总额', he ? '300' : '120');
      await enter(he ? '我（小禾）实付' : '对方（小禾）实付', he ? '300' : '70');
      await enter('用途', '旅行');
      if (he) {
        await hit('阿远');
        for (final k in ['消费名称', '用途']) {
          await enter(k, '👍🏽' * 30);
          expect(
            t
                .widget<FilledButton>(find.widgetWithText(FilledButton, '确认记账'))
                .onPressed,
            isNull,
          );
          await enter(k, k == '用途' ? '旅行' : '车票');
        }
        link.lose = true;
      } else {
        await see('车票 · 300.00');
        await hit('拆分用途');
        await enter('用途一金额', '80');
        await enter('用途二', '餐饮');
        await enter('用途二金额', '39.99');
        await see('付款差额 50.00');
        await enter('我（阿远）实付', '50');
        await see('用途差额 0.01');
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '确认记账'))
              .onPressed,
          isNull,
        );
        await enter('用途二金额', '40');
        await enter('用途二', '👍🏽' * 30);
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '确认记账'))
              .onPressed,
          isNull,
        );
        await enter('用途二', '餐饮');
        link.offline = true;
      }
      await hit('确认记账');
      await see('核对并重试');
      await vault.write(key: marker, value: 'retry');
      debugPrint('EXPENSE pending he=$he');
      return;
    }
    await hit(he ? '核对并重试 · 车票 300.00' : '核对并重试 · 出游 120.00');
    await see(he ? '家庭合计 300.00' : '家庭合计 420.00');
    await see('记账人 小禾 · 受益人 阿远');
    if (!he) {
      await see('小禾 付款 70.00');
      await see('餐饮 40.00');
    }
    for (final term in ['阿远', '旅行', '不存在']) {
      final f = find.byType(TextField).first;
      await t.enterText(f, term);
      await t.pumpAndSettle();
      expect(
        find.textContaining('车票 · 300.00'),
        term == '不存在' ? findsNothing : findsOneWidget,
      );
    }
    debugPrint('EXPENSE verified he=$he');
  });
}
