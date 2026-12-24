import 'package:crypto/crypto.dart';
import 'package:yangyang/features/plan.dart';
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
  bool offline = false, revoked = false;

  final invitations = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (RegExp('虚构心情|虚构备用|虚构院单|虚构家务|虚构私信|pregnant|报告')
        .hasMatch('$path $body')) {
      fail('个人记录外发');
    }
    if (revoked && method == 'GET' && path.endsWith('/assignments')) {
      return {'people': [], 'items': [], 'deleted': []};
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
  testWidgets('恢复日历与单次代班', (t) async {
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
      expect(notified.join(), isNot(contains('虚构心情')));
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

      const base = String.fromEnvironment('PAIR', defaultValue: '139001916');

      final a = '${base}11', b = '${base}12';
      if (round == 0) await testAccount(repo, a, '小禾');
      if (round == 1) await testAccount(repo, b, '阿远');
      final api = ApiClient(link);

      final owner = (await repo.diaryOwner())!;
      const marker = 'postpartum-test-session';
      final token = (await vault.read(key: IdentityRepository.sessionKey))!;
      final digest = sha256.convert(token.codeUnits).toString();
      if (round == 0) await vault.write(key: marker, value: digest);
      if (round == 2) {
        expect(
          await vault.read(key: marker) == digest,
          isTrue,
          reason: '冷启须复用首轮会话',
        );
        await vault.delete(key: marker);
      }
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

      const title = '代班 · 洗衣';
      Future<List<RecoveryNote>> read() => recoveryNotes(owner, verify);
      if (round == 0) {
        final today = planDay(DateTime.now());
        final raw = await repo.dailyPlans(
          owner,
          save: DailyPlan(today, '散步', 600, 20),
        );
        await repo.dailyPlans(
          owner,
          original: today,
          expected: raw,
          training: Training(Outcome.partial, 10, '虚构心情训练'),
        );
      }
      link.offline = true;
      await t.pumpWidget(
        UncontrolledProviderScope(container: c, child: const YangYangApp()),
      );
      await t.pumpAndSettle();
      await see('重新连接');
      expect(find.textContaining('虚构心情'), findsNothing);
      await hit('小家 · 个人工具');
      await see('入口已关闭');
      if (round != 1) {
        await hit('产后恢复与陪护');
        await see('恢复日历 ·');
        Future<void> fill(String label, String value) async {
          final field = find.byKey(ValueKey(label));
          await Scrollable.ensureVisible(t.element(field), alignment: 0.5);
          await t.enterText(field, value);
          await t.pumpAndSettle();
        }

        if (round == 0) {
          for (final k in ['心情', '休息', '随访']) {
            await hit(k);
            await fill('恢复日期和时间', '2025-01-01 12:00');
            await fill(k == '心情' ? '情绪感受' : '情绪感受（选填）', '虚构心情$k');
            if (k != '心情') await hit('启用这次日历提醒');
            await hit('加入恢复日历');
            await see('虚构心情$k');
          }
          await see('已到时间');
          await hit(title);
          await fill('代班日期和时间', '2027-03-04 10:00');
          await hit('仅将所选代班加入本人待办');
          await see('已加入本人待办');
          final due = (await todoRows(owner)).single.due;
          await expectLater(
            recoveryNotes(owner, verify, shift: title, due: due),
            throwsStateError,
          );
          int checks = 0;
          await expectLater(
            recoveryNotes(
              owner,
              () async => ++checks < 2,
              shift: shiftTasks.first,
              due: due,
            ),
            throwsStateError,
          );
          expect((await todoRows(owner)).single.title, title);
          await hit('暂停并关闭入口');
          await see('入口已关闭');
        } else {
          await see('虚构心情随访');
          expect(find.textContaining('已到时间'), findsNothing);
          expect((await read()).length, 3);
          expect(
            decodePlans(await repo.dailyPlans(owner))
                .values
                .single
                .training!
                .note,
            '虚构心情训练',
          );
          await hit('暂停并关闭入口');
          await see('入口已关闭');
        }
        expect(
          await archiveSources(owner, ArchiveMarks(owner), () => true),
          isEmpty,
        );
      } else {
        expect(await read(), isEmpty);
      }
      Navigator.of(t.element(find.text('个人工具'))).pop();
      await t.pumpAndSettle();
      link.offline = false;
      await hit('重新连接');
      expect(find.textContaining('虚构心情'), findsNothing);
      await hit('待办');
      await hit('家庭日程与指派');
      await hit('共享日历');

      final search = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '在当前范围查标题',
      );
      await t.enterText(search, '虚构');
      await hit('搜索');
      expect(find.textContaining('虚构心情'), findsNothing);
      await hit('开启本次指派同步');
      await see('刷新指派');

      if (round == 0) {
        await hit(title);
        await hit('指派负责人');
        final person = (await board()).people.single;
        await hit('发送申请给 ${person.name}');
        await see('核对这一次代班');
        expect(link.invitations, isEmpty);
        IdentityRepository.receiptScope.value++;
        await t.pumpAndSettle();
        expect(find.text('确认发送代班请求'), findsNothing);
        await hit('开启本次指派同步');
        await see('刷新指派');
        await hit('指派负责人');
        await hit('发送申请给 ${person.name}');
        link.revoked = true;
        await hit('确认发送代班请求');
        await see('开启本次指派同步');
        expect(link.invitations, isEmpty);
        expect((await todoRows(owner)).single.state, isNull);
        link.revoked = false;
        await hit('开启本次指派同步');
        await see('刷新指派');
        if (find.text('发送申请给 ${person.name}').evaluate().isEmpty) {
          await hit('指派负责人');
        }
        await hit('发送申请给 ${person.name}');
        await hit('确认发送代班请求');
        await see('待确认 ·');
        final msg = link.invitations.single;
        expect(
          msg.keys,
          unorderedEquals(['planned', 'dueMs', 'todo', 'recipient', 'title']),
        );
        expect(msg['title'], title);
        expect(msg['recipient'], person.ref);
      } else if (round == 2) {
        expect((await board()).items.single.title, title);
      } else {
        await see('$title · 来自');
        final item = (await board()).items.single;
        expect(item.title, title);
        expect(item.toJson().toString(), isNot(matches('虚构心情|恢复|随访|休息|做饭|孕期')));
        await hit('接受指派');
        await see('负责人 · 我');
        expect((await board()).items.single.accepted, isTrue);
        final sender = await testSession(api, a, '小禾');
        final sent = (await api.todoBoard(sender.token)).items.single;
        await api.trashTodo(
          TrashTodo(
            requestId: sent.requestId,
            revision: sent.revision,
            accepted: true,
            senderMs: 0,
            recipientMs: 0,
          ),
          sender.token,
        );
        await hit('刷新指派');
        expect((await board()).items, isEmpty);
        for (
          var i = 0;
          i < 100 && find.textContaining(title).evaluate().isNotEmpty;
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(find.textContaining(title), findsNothing);
        expect(find.text('刷新指派'), findsOneWidget);
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      c.dispose();
    }
  });
}
