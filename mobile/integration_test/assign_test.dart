import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';

import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('待办与换号', (t) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.713b';
    final previous = await vault.read(key: marker);
    final cold = previous != null;

    if (!cold) {
      final sms = await repo.sendCode(
        Platform.isIOS ? '10000008773' : '10000008776',
      );

      await repo.verify(sms, sms.developmentCode, '禾');
    }
    final owner = (await repo.diaryOwner())!;
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String s) async {
      final f =
          s.startsWith('完成 · ') ||
              s.startsWith('删除待办 · ') ||
              s.startsWith('修改内容 · ')
          ? find.byTooltip(s)
          : find.text(s);
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('私人日记');
    for (int i = 0; i < 60 && find.byType(TextField).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }

    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await t.pumpAndSettle();
    await tap('待办');
    expect(list.offset, 0);
    Future<void> waitFor(bool Function() ready) async {
      for (int i = 0; i < 100 && !ready(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue);
    }

    await waitFor(
      () => t.widget<TextField>(find.byType(TextField).first).enabled == true,
    );

    Future<void> create(String title) async {
      await t.enterText(find.byType(TextField).first, title);
      final save = find.widgetWithText(FilledButton, '保存待办');
      if (cold) {
        await t.ensureVisible(save);
        await t.pumpAndSettle();
        await t.tap(save.hitTestable());
      } else {
        final button = t.widget<FilledButton>(save);
        button.onPressed!();
        button.onPressed!();
      }
      await t.pumpAndSettle();
      await waitFor(() => find.text('$title · 未指派').evaluate().isNotEmpty);
      expect(find.text('$title · 未指派'), findsOneWidget);
    }

    if (!cold) {
      await create('周末去看海');
      await tap('设定到期时间');
      await t.enterText(find.byType(TextField).at(1), '2030-05-01 12:00');
      await tap('保存到期时间');
      await waitFor(
        () => find.textContaining('未到期 · 2030').evaluate().isNotEmpty,
      );
      final client = http.Client();
      addTearDown(client.close);
      final api = ApiClient(Transport(client));
      final sms = await api.sendCode(
        PhoneRequest(phone: Platform.isIOS ? '10000008783' : '10000008786'),
      );
      final author = await api.verifyCode(
        VerifyRequest(
          challengeId: sms.challengeId,
          code: sms.developmentCode,
          nickname: '阿远',
          device: Platform.isIOS ? 'ios' : 'android',
        ),
      );
      if ((await api.myFamilies(author.token)).items.isEmpty) {
        final invitation = await api.invitePartner(
          PartnerRequest(
            yangyangId: owner,
            requestId: const Uuid().v4(),
            intent: 'new_family',
          ),
          author.token,
        );
        await repo.authenticated(
          (a, t) => a.acceptPartner(
            InvitationAction(invitationId: invitation.invitationId),
            t,
          ),
        );
      }

      await tap('指派负责人');
      await t.enterText(find.byType(TextField).at(1), '阿远');
      await tap('保存待发送草稿');
      await waitFor(
        () => find.textContaining('待发送草稿 · 阿远').evaluate().isNotEmpty,
      );
      expect((await api.todoBoard(author.token)).items, isEmpty);
      await tap('开启本次指派同步');
      await waitFor(() => find.text('刷新指派').evaluate().isNotEmpty);
      await tap('指派负责人');
      final send = find.textContaining('发送申请给 阿远');
      await tap(t.widget<Text>(send).data!);
      await waitFor(
        () => find.textContaining('待确认 · 阿远').evaluate().isNotEmpty,
      );
      await tap('修改内容 · 周末去看海');
      await t.enterText(find.byType(TextFormField), '海边西门约会');
      await tap('保存私密草稿');
      await waitFor(() => find.textContaining('本机私密草稿').evaluate().isNotEmpty);
      final incoming = (await api.todoBoard(author.token)).items.single;
      expect(incoming.dueMs, DateTime(2030, 5, 1, 12).millisecondsSinceEpoch);
      expect(incoming.title, '周末去看海');
      expect(incoming.accepted, isFalse);
      await api.acceptTodo(
        AcceptTodo(revision: incoming.revision, requestId: incoming.requestId),
        author.token,
      );
      await api.sendTodo(
        SendTodo(
          todo: const Uuid().v4(),
          recipient: (await api.todoBoard(author.token)).people.single.ref,
          title: '取件',
        ),
        author.token,
      );
      await tap('刷新指派');
      await waitFor(
        () => find.textContaining('负责人 · 阿远').evaluate().isNotEmpty,
      );
      await tap('设定到期时间');
      await t.enterText(find.byType(TextField).at(1), '2020-05-01 12:00');
      await tap('保存到期时间');
      await waitFor(
        () => find.textContaining('逾期 · 2020').evaluate().isNotEmpty,
      );
      expect(
        (await api.todoBoard(author.token)).items
            .firstWhere((r) => r.incoming)
            .dueMs,
        DateTime(2020, 5, 1, 12).millisecondsSinceEpoch,
      );
      await tap('接受指派');
      await waitFor(() => find.textContaining('负责人 · 我').evaluate().isNotEmpty);
      expect(
        (await api.todoBoard(author.token)).items.every((e) => e.accepted),
        isTrue,
      );
      await tap('完成 · 周末去看海');
      await waitFor(() => find.text('撤销完成 · 周末去看海').evaluate().isNotEmpty);
      await tap('撤销完成 · 周末去看海');
      await waitFor(() => find.byTooltip('完成 · 周末去看海').evaluate().isNotEmpty);
      await tap('完成 · 周末去看海');
      await waitFor(() => find.text('已完成').evaluate().isNotEmpty);
      expect(
        (await api.todoBoard(author.token)).items
            .firstWhere((r) => r.incoming)
            .senderMs,
        greaterThan(0),
      );
      await tap('完成 · 取件');
      await waitFor(() => find.text('撤销完成 · 取件').evaluate().isNotEmpty);
      await tap('撤销完成 · 取件');
      await waitFor(() => find.byTooltip('完成 · 取件').evaluate().isNotEmpty);
      await tap('完成 · 取件');
      await waitFor(
        () => find.textContaining('完成人 · 我').evaluate().length == 2,
      );
      await tap('修改内容 · 周末去看海');
      await tap('保存修改');
      await waitFor(() => find.text('撤销完成 · 海边西门约会').evaluate().isNotEmpty);
      final updated = (await api.todoBoard(author.token)).items
          .firstWhere((e) => e.incoming);
      expect(updated.title, '海边西门约会');
      expect(updated.senderMs, greaterThan(0));
      expect(updated.history, hasLength(1));
      expect(updated.dueMs, DateTime(2020, 5, 1, 12).millisecondsSinceEpoch);
      await tap('修改内容 · 海边西门约会');
      await t.enterText(find.byType(TextFormField), '私密候选北门');
      await repo.authenticated(
        (api, token) => api.editTodo(
          EditTodo(
            requestId: updated.requestId,
            revision: updated.revision,
            title: '海边东门约会',
          ),
          token,
        ),
      );
      await tap('保存修改');
      await waitFor(() => find.text('开启本次指派同步').evaluate().isNotEmpty);
      await tap('开启本次指派同步');
      await waitFor(() => find.text('撤销完成 · 海边东门约会').evaluate().isNotEmpty);
      expect(find.textContaining('私密候选北门'), findsOneWidget);
      expect(
        (await api.todoBoard(author.token)).items
            .firstWhere((e) => e.incoming)
            .title,
        '海边东门约会',
      );
      final journal = await diaryRows(
        owner,
        append: {
          'author': owner,
          'time': DateTime.now().toIso8601String(),
          'subject': '自己',
          'date': false,
          'backup': false,
          'body': '海边东门约会的日记',
          'todo': incoming.todo,
        },
      );
      expect(find.byTooltip('删除待办 · 取件'), findsNothing);
      await tap('删除待办 · 海边东门约会');
      expect(find.textContaining('相关日记保留'), findsOneWidget);
      await tap('取消删除');
      expect((await api.todoBoard(author.token)).items.length, 2);
      await tap('删除待办 · 海边东门约会');
      await tap('移入回收站');
      await waitFor(() => find.text('待办回收站（1）').evaluate().isNotEmpty);
      expect((await api.todoBoard(author.token)).items.single.title, '取件');
      expect(await diaryRows(owner), journal);
      expect((await todoDrafts(owner))[incoming.todo], '私密候选北门');
      await tap('关闭指派同步');
      await create('离线买水');
      await tap('指派负责人');
      await t.enterText(find.byType(TextField).at(1), '阿远');
      await tap('保存待发送草稿');
      await waitFor(
        () => find.textContaining('待发送草稿 · 阿远').evaluate().isNotEmpty,
      );
      await vault.write(key: marker, value: owner);
    } else {
      expect(previous, owner);
      expect((await todoDrafts(owner)).values, contains('私密候选北门'));
      expect((await diaryRows(owner)).first['body'], '海边东门约会的日记');
      expect(find.byTooltip('删除待办 · 海边东门约会'), findsNothing);
      expect(find.text('接受指派'), findsNothing);
      if (await vault.read(key: '$marker.offline') == null) {
        await tap('设定到期时间');
        await t.enterText(find.byType(TextField).at(1), '2031-01-01 08:00');
        await tap('保存到期时间');
        await waitFor(
          () => find.textContaining('未到期 · 2031').evaluate().isNotEmpty,
        );
        await tap('完成 · 离线买水');
        await waitFor(() => find.text('撤销完成 · 离线买水').evaluate().isNotEmpty);
        await tap('撤销完成 · 离线买水');
        await waitFor(() => find.byTooltip('完成 · 离线买水').evaluate().isNotEmpty);
        await tap('完成 · 离线买水');
        await waitFor(
          () => find.textContaining('完成人 · 我').evaluate().length == 1,
        );
        await waitFor(
          () =>
              t
                  .widget<IconButton>(
                    find.ancestor(
                      of: find.byTooltip('修改内容 · 离线买水'),
                      matching: find.byType(IconButton),
                    ),
                  )
                  .onPressed !=
              null,
        );
        await tap('修改内容 · 离线买水');
        await waitFor(() => find.byType(TextFormField).evaluate().isNotEmpty);
        await t.enterText(find.byType(TextFormField), '南门买水');
        await tap('保存修改');
        await waitFor(() => find.text('撤销完成 · 南门买水').evaluate().isNotEmpty);
        await tap('删除待办 · 南门买水');
        await tap('取消删除');
        expect(find.text('撤销完成 · 南门买水'), findsOneWidget);
        await tap('删除待办 · 南门买水');
        await tap('移入回收站');
        await waitFor(() => find.text('待办回收站（2）').evaluate().isNotEmpty);
        await vault.write(key: '$marker.offline', value: 'yes');
        debugPrint('OFFLINE_SAVED');
      } else {
        expect(find.text('撤销完成 · 南门买水'), findsNothing);
        await tap('待办回收站（2）');
        expect(find.text('南门买水'), findsOneWidget);
        expect(find.text('海边东门约会'), findsOneWidget);
        expect(find.textContaining('回收站到期'), findsNWidgets(2));
        await vault.delete(key: '$marker.offline');
        await vault.delete(key: marker);

        debugPrint('OFFLINE_RESTORED');
      }
    }
    debugPrint('ASSIGN_OK cold=$cold');
  });
}
