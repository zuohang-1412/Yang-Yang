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
  testWidgets('本人补货汇总', (t) async {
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

    final base = Platform.isAndroid ? '1390014881' : '1390014882';
    final a = '${base}1', b = '${base}2';
    final cold = await repo.diaryOwner() != null;
    if (!cold) await testAccount(repo, a, '小禾');
    final api = ApiClient(link);
    final peer = await testSession(api, b, '阿远');
    final owner = (await repo.diaryOwner())!;
    Future<TodoBoard> board() =>
        repo.authenticated((api, t) => api.todoBoard(t));
    if ((await board()).people.isEmpty) {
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

    Future<bool> verify() async => await repo.diaryOwner() == owner;
    Future<void> seed(String location, int floor) async {
      final id = const Uuid().v4();
      await localInventory(
        owner,
        verify,
        add: {
          'id': id,
          'name': '米',
          'location': location,
          'quantity': 1,
          'unit': '袋',
        },
      );
      if (floor > 0) {
        await localInventory(owner, verify, reminder: (item: id, floor: floor));
      }
      if (location == '厨房') {
        for (final d in ['01', '02']) {
          await localInventory(
            owner,
            verify,
            batch: (
              id: const Uuid().v4(),
              item: id,
              quantity: 1,
              bought: '2026-01-$d',
              expires: '2027-01-01',
              cents: 100,
            ),
          );
        }
      }
      if (location == '仓库') {
        await localInventory(
          owner,
          verify,
          use: (
            id: const Uuid().v4(),
            item: id,
            batch: null,
            quantity: 1,
            discard: false,
          ),
        );
      }
    }

    if (!cold) {
      await seed('厨房', 4);
      await seed('仓库', 2);
      await seed('齐平', 1);
      await seed('关闭', 0);
    }
    Future<void> open() async {
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      link.offline = false;
      await hit('重新连接');
      await hit('待办');

      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
    }

    await open();
    await see('米 · 厨房 · 余量 3 袋 · 下限 4 袋');
    await see('第2批 · 2026-01-02 · 剩 1 袋');
    await see('米 · 仓库 · 余量 0 袋');
    expect(find.textContaining('米 · 齐平'), findsNothing);
    expect(find.textContaining('米 · 关闭'), findsNothing);
    await see('采购单暂无法核实');
    await hit('家庭日程与指派');
    await hit('开启本次指派同步');
    await see('刷新指派');
    if (!cold) {
      await hit('厨房');
      final person = (await board()).people.single;
      await hit('选择 ${person.name}');
      await hit('确认邀请采购');
      await see('已有采购单 · 待接受');
      final request = (await board()).items.single;
      await api.acceptTodo(
        AcceptTodo(requestId: request.requestId, revision: request.revision),
        peer.token,
      );
      await hit('刷新指派');
    }
    await see('已有采购单 · 已接受待买');
    expect(find.textContaining('已有采购单 · 已接受待买'), findsOneWidget);
    link.offline = true;
    await hit('刷新指派');
    await see('采购单暂无法核实');
    expect(find.textContaining('已接受待买'), findsNothing);
    link.offline = false;
    if (cold) {
      await hit('厨房');
      await hit('关闭提醒（保留采购单）');
      await t.pumpAndSettle();
      expect(find.textContaining('米 · 厨房'), findsNothing);
      expect((await board()).items.single.accepted, isTrue);
      final id =
          (await localInventory(
                owner,
                verify,
              )).items.singleWhere((r) => r['location'] == '仓库')['id']
              as String;
      await localInventory(
        owner,
        verify,
        batch: (
          id: const Uuid().v4(),
          item: id,
          quantity: 2,
          bought: '2026-01-03',
          expires: '2027-01-01',
          cents: 100,
        ),
      );
      await hit('重新核对库存');
      await see('暂无不足或待核对的物品');
      await repo.signOut();
      await t.pumpAndSettle();
      expect(find.text('汇总补货建议'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await testAccount(repo, '${base}3', '新用户');
      await open();
      await see('还没有物品');
      expect(find.text('厨房'), findsNothing);
    }
    debugPrint('RESTOCK_OK cold=$cold');
  });
}
