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
    if (lose && method == 'POST' && path == '/v1/expenses/budget') {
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
  testWidgets('分类预算', (t) async {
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
    final cold = owner != null && await repo.pendingBudget(owner) != null;
    final he = Platform.isAndroid;
    if (!cold && owner == null) {
      final user = await testAccount(
        repo,
        he ? '13900011891' : '13900011893',
        he ? '阿远' : '小禾',
      );
      {
        final api = ApiClient(link);
        final peer = await testSession(
          api,
          he ? '13900011892' : '13900011894',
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
      }
    }
    link.offline = true;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('洗衣液'), findsNothing);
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
    Future<void> fill(String field, String value) async {
      final f = find.widgetWithText(TextFormField, field);
      await Scrollable.ensureVisible(t.element(f), alignment: 0.5);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
      expect(
        t
            .widget<EditableText>(
              find.descendant(of: f, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        value,
        reason: field,
      );
    }

    const amount = '预算、提醒、预留或实付金额（元）';
    Future<void> category(String name) async {
      await fill('用途分类', name);
      await hit('核对本月预算');
    }

    Future<void> verify(
      String limit,
      String spent,
      String reserved,
      String free,
    ) async {
      await see('家庭月预算 380.00 元');
      await see('家庭合计 36.00 元');
      expect(find.text('月预算 $limit.00 元'), findsOneWidget);
      await see('已花 $spent.00 元');
      await see('计划预留 $reserved.00 元');
      await see('可安排 $free.00 元');
    }

    if (const bool.fromEnvironment('RESUME_TRANSFER')) {
      expect(cold, isTrue);
      await see('重试预算核对');
    } else {
      if (const bool.fromEnvironment('VERIFY_RESTART')) {
        expect(owner, isNotNull);
        await see('家庭合计 36.00');
        await hit('查看分类预算');
        await hit('核对本月预算');
        await see('可安排 264.00');
        await see('已花 36.00');
        await see('计划预留 0.00');
        expect(find.textContaining('已花与预留合计达到'), findsNothing);
        expect(find.textContaining('确认收货'), findsNothing);
        return;
      }
      if (!cold) {
        await hit('查看分类预算');
        await hit('核对本月预算');
        await see('已花 0.00');
        await fill(amount, '300');
        await hit('设置月预算');
        await see('可安排 300.00');
        await fill(amount, '35');
        await hit('设置本人提醒（0 关闭）');
        await see('本人提醒金额 35.00');
        await fill(amount, '30');
        await fill('预留名称', '洗衣液');
        await hit('仅添加待购');
        await see('待购 洗衣液');
        await see('已花 0.00');
        await see('计划预留 0.00');
        await see('可安排 300.00');
        await fill(amount, '30');
        await hit('待购 洗衣液 · 设置预留');
        await see('可安排 270.00');
        await fill(amount, '36');
        await hit('核对付款');
        link.lose = true;
        await hit('确认未登记，实付替换预留');
      }
      await see('重试预算核对');
      if (!cold && const bool.fromEnvironment('STOP_AFTER_LOSS')) return;
      await hit(
        '重试预算核对 · ${DateTime.now().year * 100 + DateTime.now().month} 日用品  36.00',
      );
      await see('可安排 264.00');
      await see('已花与预留合计达到');
      await hit('已花与预留合计达到你的提醒金额 · 知道了');
      await hit('确认收货 · 洗衣液');
      await see('可安排 264.00');
      await hit('核对本月预算');
      await see('已花 36.00');
      await see('计划预留 0.00');
      await see('可安排 264.00');
      expect(find.textContaining('已花与预留合计达到'), findsNothing);
      if (!const bool.fromEnvironment('TRANSFER')) return;
      await fill(amount, '30');
      await fill('预留名称', '纸巾');
      await hit('添加计划预留');
      await see('可安排 234.00');
      await category('旅行');
      await see('未设置月预算');
      await fill(amount, '80');
      await hit('设置月预算');
      await verify('80', '0', '0', '80');
      await category('日用品');
      await verify('300', '36', '30', '234');
      await fill(amount, '80');
      await fill('调入分类', '旅行');
      await hit('查看分类预算');
      await hit('查看分类预算');
      expect(find.text('旅行'), findsWidgets);
      expect(find.text('80'), findsWidgets);
      for (final field in ['用途分类', '预算月份（年月六位）']) {
        final now = DateTime.now();
        await fill(field, '1');
        await fill(
          field,
          field == '用途分类' ? '日用品' : '${now.year * 100 + now.month}',
        );
        await hit('调拨预算');
        await see('请核对月份、分类、金额和预留名称');
        await fill(amount, '80');
        await hit('调拨预算');
        await see('请填写不同的调入分类');
        await fill('调入分类', '旅行');
      }
      await fill(amount, '235');
      await fill('调入分类', '日用品');
      await hit('调拨预算');
      await see('请填写不同的调入分类');
      await fill('调入分类', '旅行');
      await hit('调拨预算');
      await see('调拨金额须大于零');
      await fill(amount, '80');
      await hit('调拨预算');
      await verify('220', '36', '30', '154');
      await category('旅行');
      await verify('160', '0', '0', '160');
      await fill(amount, '160');
      await fill('调入分类', '日用品');
      link.lose = true;
      await hit('调拨预算');
      await see('重试预算核对');
      if (const bool.fromEnvironment('STOP_TRANSFER')) return;
    }
    final now = DateTime.now();
    await hit('重试预算核对 · ${now.year * 100 + now.month} 旅行 日用品 160.00');
    await verify('0', '0', '0', '0');
    await hit('核对本月预算');
    await verify('0', '0', '0', '0');
    await category('日用品');
    await verify('380', '36', '30', '314');
  });
}
