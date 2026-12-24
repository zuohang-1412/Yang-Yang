import 'package:yangyang/features/archive_marks.dart';
import 'package:flutter/services.dart' show MethodChannel;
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
    if (RegExp('虚构收藏|虚构备用|虚构院单|虚构家务|虚构私信|pregnant|报告')
        .hasMatch('$path $body')) {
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
  testWidgets('私人收藏与脱敏采购', (t) async {
    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const reminders = MethodChannel('yangyang/reminders');
    final messenger = t.binding.defaultBinaryMessenger;
    final notified = <String>[];
    messenger.setMockMethodCallHandler(reminders, (call) async {
      notified.add(call.arguments.toString());
      return call.method == 'authorized' ? true : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(reminders, null);
      expect(notified.join(), isNot(contains('虚构收藏')));
    });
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

      const title = '采购 · 鸡蛋 × 3 个';
      Future<Favorites> read() => mealFavorites(owner, verify);
      if (round != 2) expect(await read(), isEmpty);
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      await see('重新连接');

      expect(find.textContaining('虚构收藏'), findsNothing);
      await hit('小家 · 个人工具');
      await see('入口已关闭');
      expect(find.text('新增收藏'), findsNothing);
      if (round != 1) {
        await hit('孕产饮食与课程');
        await see('新增收藏');
        Future<void> fill(String label, String value) async {
          final field = find.byKey(ValueKey(label));
          await Scrollable.ensureVisible(t.element(field), alignment: 0.5);
          await t.enterText(field, value);
          await t.pumpAndSettle();
        }

        if (round == 0) {
          for (final k in ['课程', '音乐', '月子餐']) {
            await hit('新增收藏');
            await hit(k);
            await fill('收藏标题', '虚构收藏$k');
            await fill('资料来源', '虚构收藏来源');
            await fill('个人禁忌', '虚构收藏禁忌');
            await fill('私密备注', '虚构收藏备注');
            if (k == '月子餐') {
              await hit('选择食材与用量');
              await fill('鸡蛋（个）', '3');
              await fill('番茄（个）', '2');
            }
            await hit('保存收藏');
            await see('虚构收藏$k');
          }
          await hit('虚构收藏课程');
          await hit('修改收藏');
          await fill('收藏标题', '虚构收藏课堂');
          await hit('保存收藏');
          await hit('虚构收藏课堂');
          await hit('删除收藏');
          await hit('确认删除收藏');
          expect((await read()).length, 2);
          Future<void> preview() async {
            await hit('虚构收藏月子餐');
            await hit('生成买菜单');
            await hit(title);
          }

          await preview();
          await hit('取消操作');
          expect(await todoRows(owner), isEmpty);
          await preview();
          await hit('确认加入本人采购');
          await see('已加入本人待办');
          expect((await todoRows(owner)).single.title, title);
          final e = (await read()).entries.firstWhere(
            (e) => e.value.kind == '月子餐',
          );
          Future<void> rejected(
            Set<String> keys,
            Future<bool> Function() check,
          ) async {
            await expectLater(
              mealFavorites(
                owner,
                check,
                id: e.key,
                expected: e.value,
                buy: keys,
              ),
              throwsStateError,
            );
            expect((await todoRows(owner)).single.title, title);
          }

          await rejected({'鸡蛋'}, verify);
          await rejected({'番茄', '鸡蛋'}, verify);
          int checks = 0;
          await rejected({'番茄'}, () async => ++checks < 3);
          final v = e.value;
          await mealFavorites(
            owner,
            verify,
            id: e.key,
            expected: v,
            save: (
              kind: v.kind,
              title: v.title,
              source: v.source,
              caution: v.caution,
              note: v.note,
              foods: {'鸡蛋': 4, '番茄': 2},
            ),
          );
          await rejected({'番茄'}, verify);
          await expectLater(
            mealFavorites(
              owner,
              verify,
              id: e.key,
              expected: (await read())[e.key],
              buy: {'番茄', '鸡蛋'},
            ),
            throwsStateError,
          );
          expect((await todoRows(owner)).single.title, title);
        } else {
          await see('虚构收藏音乐');
          await hit('虚构收藏月子餐');
          await see('鸡蛋 4 个');
          await see('虚构收藏禁忌');
        }
        expect(
          await archiveSources(owner, ArchiveMarks(owner), () => true),
          isEmpty,
        );
        expect(
          await repo.personalStage(
            owner,
            IdentityRepository.sessionRevision.value,
          ),
          PersonalStage.off,
        );
        await hit('新增收藏');
        await fill('收藏标题', '虚构收藏未保存');
        await hit('选择孕期');
        expect(find.textContaining('虚构收藏'), findsNothing);
        await hit('孕产饮食与课程');
        await see('虚构收藏音乐');
        await hit('暂停并关闭入口');
        await see('入口已关闭');
        expect(find.textContaining('虚构收藏'), findsNothing);
      }
      if (round == 2) {
        await hit('孕产饮食与课程');
        await hit('虚构收藏月子餐');
        await hit('生成买菜单');
        await hit('采购 · 番茄 × 2 个');
        final late = t
            .widget<TextButton>(find.widgetWithText(TextButton, '确认加入本人采购'))
            .onPressed!;
        IdentityRepository.receiptScope.value++;
        await t.pumpAndSettle();
        late();
        await t.pumpAndSettle();
        expect(find.textContaining('番茄'), findsNothing);
        expect((await todoRows(owner)).single.title, title);
      }
      Navigator.of(t.element(find.text('个人工具'))).pop();
      await t.pumpAndSettle();
      link.offline = false;
      await hit('重新连接');
      expect(find.textContaining('虚构收藏'), findsNothing);
      await hit('待办');
      await hit('家庭日程与指派');
      await hit('共享日历');

      final search = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '在当前范围查标题',
      );
      await t.enterText(search, '虚构');
      await hit('搜索');
      expect(find.textContaining('虚构收藏'), findsNothing);
      await hit('开启本次指派同步');
      await see('刷新指派');
      if (round == 0) {
        expect(
          (await todoRows(owner)).where((e) => e.title == title),
          hasLength(1),
        );
        await see('$title · 负责人 · 我');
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
          isNot(matches('虚构收藏|虚构备用|虚构私信|虚构院单|虚构家务|报告|柜子|架子|待产|私人物品|孕期|预约')),
        );
        await hit('接受并加入采购单');
        await see('负责人 · 我');
        expect((await board()).items.single.accepted, isTrue);
      } else {
        expect((await board()).items.single.accepted, isFalse);
        expect((await read()).length, 2);
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      c.dispose();
    }
  });
}
