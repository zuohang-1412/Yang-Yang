import 'package:uuid/uuid.dart';
import 'package:yangyang/features/diary_store.dart';

import 'accounts.dart';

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

  final invitations = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp('虚构备用|虚构院单|虚构家务|虚构私信|pregnant|报告').hasMatch('$path $body')) {
      fail('个人记录外发');
    }
    if (offline) throw const ApiFailure('network');
    if (path.endsWith('/assignments') && method == 'POST') {
      invitations.add(body!);
    }
    return super.send(method, path, body: body, token: token);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('待产包核对与逐件邀请', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    final link = _Link();
    addTearDown(link.close);
    const restart = bool.fromEnvironment('RESTART');
    for (final round in restart ? [2, 1] : [0]) {
      final c = ProviderContainer(
        overrides: [
          identityProvider.overrideWithValue(
            IdentityRepository(ApiClient(link), vault),
          ),
        ],
      );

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

      const base = String.fromEnvironment('PAIR', defaultValue: '139001883');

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

      const towel = (name: '毛巾', count: 7, unit: '条');
      const title = '采购 · 毛巾 × 3 条';
      if (round == 0) {
        for (final location in ['柜子', '架子']) {
          final id = const Uuid().v4();
          await localInventory(
            owner,
            verify,
            add: {
              'id': id,
              'name': '毛巾',
              'location': location,
              'quantity': 1,
              'unit': '条',
            },
          );
          if (location == '柜子') {
            await localInventory(
              owner,
              verify,
              batch: (
                id: const Uuid().v4(),
                item: id,
                quantity: 2,
                bought: '2026-01-01',
                expires: '2027-01-01',
                cents: 1,
              ),
            );
          }
        }
        final initial = (await hospitalBag(owner, verify, add: towel)).single;
        expect(initial.stock, 4);
        expect(bagGap(initial), 3);
        await hospitalBag(owner, verify, toggle: initial, prepared: 2);
        await expectLater(
          hospitalBag(owner, verify, buy: initial),
          throwsStateError,
        );
        final stockId = const Uuid().v4();
        final before = (await hospitalBag(
          owner,
          verify,
          add: (name: '拖鞋', count: 1, unit: '双'),
        )).last;
        await localInventory(
          owner,
          verify,
          add: {
            'id': stockId,
            'name': '拖鞋',
            'location': '门口',
            'quantity': 1,
            'unit': '双',
          },
        );
        await expectLater(
          hospitalBag(owner, verify, buy: before),
          throwsStateError,
        );
        final enough = (await hospitalBag(owner, verify)).last;
        expect(bagGap(enough), 0);
        await expectLater(
          hospitalBag(owner, verify, buy: enough),
          throwsStateError,
        );
        await localInventory(
          owner,
          verify,
          add: {
            'id': const Uuid().v4(),
            'name': '拖鞋',
            'location': '柜子',
            'quantity': 1,
            'unit': '只',
          },
        );
        final mixed = (await hospitalBag(owner, verify)).last;
        expect(mixed.mixed, isTrue);
        await expectLater(
          hospitalBag(owner, verify, buy: mixed),
          throwsStateError,
        );
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      await see('重新连接');
      if (round == 2) {
        expect((await hospitalBag(owner, verify)).first.packed, 2);
      }
      const plan = (
        season: '冬',
        hospital: '虚构院单 毛巾',
        family: '虚构家务',
        names: '虚构备用',
      );
      expect(await bagPlan(owner, verify), round == 2 ? plan : emptyPlan);
      expect(find.textContaining('虚构备用'), findsNothing);
      await hit('小家 · 个人工具');
      await see('入口已关闭');
      expect(find.text('家庭准备清单'), findsNothing);
      if (round == 0) {
        await hit('选择孕期');
        await hit('给未来的宝宝写信');
        await see('还没有保存的信');
        await t.enterText(find.byType(TextField).first, '虚构私信');
        await hit('保存新信');
        await see('出生后选择孩子');
        await hit('家庭准备清单');
        await see('备用名字');
        await hit('冬');
        for (final e in {
          '医院清单（本人录入）': plan.hospital,
          '家庭需要与分工草稿': plan.family,
          '备用名字': plan.names,
        }.entries) {
          await t.enterText(find.byKey(ValueKey(e.key)), e.value);
        }
        await hit('保存准备记录');
        await see('准备记录已保存在本人设备');
        await expectLater(
          bagPlan(owner, verify, expected: emptyPlan, save: plan),
          throwsStateError,
        );
        var checks = 0;
        await expectLater(
          bagPlan(
            owner,
            () async => ++checks == 1,
            expected: plan,
            save: emptyPlan,
          ),
          throwsStateError,
        );
        expect(await bagPlan(owner, verify), plan);
        await hit('待产包清单');
        await see('调整毛巾数量');
        await t.enterText(find.byType(TextFormField).last, '2');
        await t.pumpAndSettle();
        await hit('调整毛巾数量');
        await t.enterText(find.byKey(const ValueKey('bagcount')), '6');
        expect(
          t
              .widget<TextButton>(
                find.widgetWithText(TextButton, '加入本人待办 · 毛巾 × 3 条'),
              )
              .onPressed,
          isNull,
        );
        await hit('刷新清单与库存');
        await hit('取消调整');
        expect(await todoRows(owner), isEmpty);
        for (final amount in ['8', '7']) {
          await hit('调整毛巾数量');
          await t.enterText(find.byKey(const ValueKey('bagcount')), amount);
          await hit('保存需要数量');
          await see('毛巾 · 需要 $amount 条');
        }
        await t.enterText(find.byType(TextFormField).last, '2');
        await t.pumpAndSettle();
        link.offline = false;
        await hit('加入本人待办 · 毛巾 × 3 条');
        await see('同名待办已存在');
        link.offline = true;
        await hit('暂停并关闭入口');
        await see('入口已关闭');
        expect(find.text('虚构备用'), findsNothing);
      }
      Navigator.of(t.element(find.text('入口已关闭'))).pop();
      await t.pumpAndSettle();
      link.offline = false;
      await hit('重新连接');
      if (round == 2) {
        await hit('小家 · 个人工具');
        await see('入口已关闭');
        await hit('选择孕期');
        await hit('家庭准备清单');
        await see('虚构备用');
        await see('虚构院单');
        await hit('给未来的宝宝写信');
        await see('第 1 封');
        await hit(t.widget<Text>(find.textContaining('第 1 封')).data!);
        await see('虚构私信');
        Navigator.of(t.element(find.text('家庭准备清单'))).pop();
        await t.pumpAndSettle();
      }
      link.offline = true;
      await hit('待办');
      await hit('待产包清单');
      if (round == 0) {
        await see('库存 4 条');
        for (final field in {
          'bagname': '私人物品',
          'bagcount': '1',
          'bagunit': '件',
        }.entries) {
          await t.enterText(find.byKey(ValueKey(field.key)), field.value);
        }
        await hit('添加到本人清单');
      }
      if (round != 1) {
        await see('库存 4 条');
        await see('已备 2 条');
        await see('私人物品');
        if (round == 2) await see('同名待办已存在');
      } else {
        await see('添加到本人清单');
        expect(find.textContaining('私人物品'), findsNothing);
        expect(await hospitalBag(owner, verify), isEmpty);
      }
      link.offline = false;
      await hit('家庭日程与指派');
      await hit('开启本次指派同步');
      await see('刷新指派');
      if (round == 0) {
        expect(
          (await todoRows(owner)).where((e) => e.title == title),
          hasLength(1),
        );
        expect(find.text('调整毛巾数量'), findsNothing);
        await see('$title · 负责人 · 我');
        await see('同名待办已存在');
        final person = (await board()).people.single;
        await hit('预览邀请 · ${person.name}');
        expect((await board()).items, isEmpty);
        await hit('确认发送采购邀请');
        await see('待接受 ·');
        final msg = link.invitations.single;
        expect(
          msg.keys,
          unorderedEquals(['planned', 'dueMs', 'todo', 'recipient', 'title']),
        );
        expect(msg['title'], title);
        expect(msg['planned'], 3);
        expect(msg['recipient'], person.ref);
      } else if (round == 1) {
        await see('$title · 来自');
        final item = (await board()).items.single;
        expect(item.title, title);
        expect(item.planned, 3);
        expect(
          item.toJson().toString(),
          isNot(matches('虚构备用|虚构私信|虚构院单|虚构家务|报告|柜子|架子|待产|私人物品|孕期|预约')),
        );
        await hit('接受并加入采购单');
        await see('负责人 · 我');
        expect((await board()).items.single.accepted, isTrue);
      } else {
        expect((await board()).items.single.accepted, isFalse);
        expect((await hospitalBag(owner, verify)).first.stock, 4);
        final before = (await hospitalBag(
          owner,
          verify,
          add: (name: '袜子', count: 2, unit: '双'),
        )).last;
        final attempts = await Future.wait([
          for (var i = 0; i < 2; i++)
            hospitalBag(
              owner,
              verify,
              buy: before,
            ).then((_) => true, onError: (Object _) => false),
        ]);
        expect(attempts, [true, false]);
        await expectLater(
          saveShopping(owner, [(title: '采购 · 袜子 1双', count: 1)], verify),
          throwsStateError,
        );
        final job = (await todoRows(owner))
            .singleWhere((e) => e.title.contains('袜子'));
        await transitionRestock(
          owner,
          job,
          verify,
          completed: DateTime.now().millisecondsSinceEpoch,
        );
        final done = (await hospitalBag(owner, verify)).last;
        expect(done.stock, 0);
        await expectLater(
          hospitalBag(owner, verify, buy: done),
          throwsStateError,
        );
        await hit('刷新清单与库存');
        await see('加入本人待办 · 袜子 × 2 双');
        await hit('加入本人待办 · 袜子 × 2 双');
        await see('已核对，仍需补购');
        final lateConfirm = t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '已核对，仍需补购'))
            .onPressed!;
        IdentityRepository.receiptScope.value++;
        await t.pumpAndSettle();
        expect(find.text('已核对，仍需补购'), findsNothing);
        expect(find.textContaining('私人物品'), findsNothing);
        lateConfirm();
        await t.pumpAndSettle();
        expect(
          (await todoRows(owner)).where((e) => e.title.contains('袜子')),
          hasLength(1),
        );
        await hit('待产包清单');
        await see('加入本人待办 · 袜子 × 2 双');
        await hit('加入本人待办 · 袜子 × 2 双');
        await hit('已核对，仍需补购');
        await see('已加入本人待办');
        expect(
          (await todoRows(owner)).where((e) => e.title.contains('袜子')),
          hasLength(2),
        );
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      c.dispose();
    }
  });
}
