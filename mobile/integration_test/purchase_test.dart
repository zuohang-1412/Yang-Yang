import 'dart:convert';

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
  bool offline = false;

  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('双端离线补货', (t) async {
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

    final sender = Platform.isAndroid;
    const a = '13900148111', b = '13900148112';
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
    final queued = await statusQueue(owner);
    final replay = queued.isNotEmpty;
    if (replay) {
      debugPrint(
        'R01 cold queued ${jsonDecode(queued.values.single)['operatedMs']}',
      );
    }
    link.offline = false;
    await hit('重新连接');
    await hit('待办');
    await hit('家庭日程与指派');
    await hit('开启本次指派同步');
    await see('刷新指派');
    Future<void> type(String key, String value) async {
      final f = find.byKey(ValueKey(key));
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
      await t.enterText(f, value);
      await t.pumpAndSettle();
    }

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
    if (!replay && live.senderMs == 0 && live.recipientMs == 0) {
      if (!sender && !(await board()).items.single.accepted) {
        await hit('接受并加入采购单');
      }
      await see('待买 · 采购');
      expect((await board()).items.single.incoming, !sender);
      await type('paid', '36');
      link.offline = true;
      await hit('标记已购');
      await see('放弃草稿');
      final op = jsonDecode((await statusQueue(owner)).values.single);
      expect(op['paid'], 3601);
      debugPrint("R01 offline ${op['operatedMs']}");
      return;
    }
    await see('已购 · 采购');
    final row = (await board()).items.single;
    if (replay) {
      expect(
        sender ? row.senderMs : row.recipientMs,
        jsonDecode(queued.values.single)['operatedMs'],
      );
    }
    expect(await statusQueue(owner), isEmpty);
    await hit('已购 · 采购 · 洗衣液 × 2 瓶');
    expect(find.textContaining('数量或实付不同'), findsNothing);
    expect(
      find.textContaining('实付 ¥36.00'),
      row.senderMs == 0 || row.recipientMs == 0
          ? findsOneWidget
          : findsNWidgets(2),
    );
    expect(row.incoming, !sender);
    if (row.senderMs > 0 && row.recipientMs > 0) {
      expect(find.textContaining('已购 · 采购'), findsOneWidget);
      expect(
        find.textContaining(sender ? '负责人 · 阿远' : '负责人 · 我'),
        findsOneWidget,
      );
      for (final ms in [row.senderMs, row.recipientMs]) {
        final time = DateTime.fromMillisecondsSinceEpoch(ms)
            .toString()
            .substring(0, 19);
        expect(find.textContaining(time), findsOneWidget);
      }
      final stock = (await localInventory(
        owner,
        () async => await repo.diaryOwner() == owner,
      )).items;
      if (sender) {
        expect(stock.single['quantity'], 1);
        expect(stock.single['minimum'], 0);
      } else {
        expect(stock, isEmpty);
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await repo.signOut();
      await testAccount(repo, sender ? '13900148113' : '13900148114', '小树');
      final other = (await repo.diaryOwner())!;
      expect(other, isNot(owner));
      expect((await board()).items, isEmpty);
      expect(await statusQueue(other), isEmpty);
      expect(
        (await localInventory(
          other,
          () async => await repo.diaryOwner() == other,
        )).items,
        isEmpty,
      );
    }
    debugPrint(
      'R01 replay ${row.senderMs} ${row.recipientMs} incoming=${row.incoming}',
    );
  });
}
