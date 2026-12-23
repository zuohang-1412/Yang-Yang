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
  bool offline = false, lose = false, missing = false;

  bool reject = false;
  final invitations = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (path.endsWith('/assignments') && method == 'POST') {
      if (reject) {
        reject = false;
        throw const ApiFailure('unavailable');
      }
      invitations.add(body!);
    }
    final result = await super.send(method, path, body: body, token: token);
    if (missing && method == 'GET' && path.endsWith('/assignments')) {
      missing = false;
      return {...result, 'people': []};
    }
    if (lose && path.endsWith('/assignments') && method == 'POST') {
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
  testWidgets('补货交接', (t) async {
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

    if (round == 0) {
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
      if (round >= 2) link.offline = true;
      await hit('待办');

      if (round >= 2) {
        await see(round == 2 ? '负责人待核对' : '指派结果待核对');
        link.offline = false;
        expect(find.textContaining('采购 · 米 × 5 袋 · 负责人 · 我'), findsNothing);
      }
      await hit('家庭日程与指派');
      await hit('开启本次指派同步');
      await see('刷新指派');
    }

    await open();
    const title = '采购 · 米 × 5 袋';
    if (round == 1) {
      await see('$title · 来自');
      expect(find.textContaining('厨房'), findsNothing);
      await hit('接受并加入采购单');
      await see('负责人 · 我');
      expect((await board()).items.single.accepted, isTrue);
    } else {
      await hit('按位置找物品');
      await see('登记物品');
      await hit('汇总补货建议');
      await see('米 · 厨房 · 余量 3 袋');
      final person = (await board()).people.single;
      if (round == 0) {
        await hit('选择补货 · 仓库');
        await hit('预览待办');
        await hit('确认生成本人待办');
        await see('我已购（不记账、不入库）');
        await hit('我已购（不记账、不入库）');
        await see('已购 · 我');
        await hit('选择补货 · 厨房');
        await hit('取消');
        expect((await todoRows(owner)).length, 1);
        await hit('选择补货 · 厨房');
        await t.enterText(find.byKey(const ValueKey('restockCount')), '5');
        await hit('预览待办');
        await see(title);
        await hit('确认生成本人待办');
        await see('$title · 负责人 · 我');
        final invite = '预览邀请 · ${person.name}';
        await hit(invite);
        await hit('取消');
        expect((await board()).items, isEmpty);
        await hit(invite);
        link.missing = true;
        await hit('确认发送采购邀请');
        await see('开启本次指派同步');
        await see('我已购（不记账、不入库）');
        expect((await board()).items, isEmpty);
        await hit('开启本次指派同步');
        await see(invite);
        expect(link.invitations, isEmpty);
        await hit(invite);
        link.reject = true;
        await hit('确认发送采购邀请');
        await see('开启本次指派同步');
        await see('我已购（不记账、不入库）');
        await hit('开启本次指派同步');
        await see(invite);
        await hit(invite);
        await hit('确认发送采购邀请');
        await see('待接受 ·');
        await hit('撤回邀请，保留本人待办');
        await see(invite);
        expect((await board()).items, isEmpty);
        await hit(invite);
        link.lose = true;
        await hit('确认发送采购邀请');
        await see('开启本次指派同步');
        expect(link.lose, isFalse);
        await hit('开启本次指派同步');
        await see('待接受 ·');
        expect((await board()).items.single.accepted, isFalse);
        expect(link.invitations, hasLength(2));
        for (final msg in link.invitations) {
          expect(
            msg.keys,
            unorderedEquals(['planned', 'dueMs', 'todo', 'recipient', 'title']),
          );
          expect(msg['title'], title);
          expect(msg['planned'], 5);
        }
        expect(
          link.invitations.first['todo'],
          isNot(link.invitations.last['todo']),
        );
      } else {
        await see('负责人 · ${person.name}');
        await see('已有采购单 · 已接受待买');
        expect((await todoRows(owner)).length, 2);
        expect(
          (await todoRows(owner)).singleWhere((r) => r.title == title).state,
          'sent',
        );
        if (round == 3) {
          await repo.signOut();
          await t.pumpAndSettle();
          expect(find.text('汇总补货建议'), findsNothing);
          await t.pumpWidget(const SizedBox.shrink());
          await testAccount(repo, '${base}13', '新用户');
          expect(await todoRows((await repo.diaryOwner())!), isEmpty);
        }
      }
    }
    debugPrint('HANDOFF_OK round=$round android=${Platform.isAndroid}');
  });
}
