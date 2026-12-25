import 'package:yangyang/api/transport.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/todo.dart';

final deletedAt = DateTime.now().millisecondsSinceEpoch;

class LostReply extends Fake implements Transport {
  bool visible = true;
  String recipient = '阿远';
  int writes = 0;
  bool allowEdits = false;
  final revisions = <int>[];
  bool switchOnReply = false;
  int sends = 0;
  final deleted = <DeletedTodo>[];
  AssignedTodo? saved;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/trash')) {
      deleted.add(DeletedTodo(todo: saved!.todo, deletedMs: deletedAt));
      saved = null;
      throw const ApiFailure('network');
    }
    if (allowEdits && (path.endsWith('/edit') || path.endsWith('/due'))) {
      final old = saved!;
      final revision = body!['revision'] as int;
      revisions.add(revision);
      if (revision != old.revision || body['requestId'] != old.requestId) {
        throw StateError('conflict');
      }
      saved = AssignedTodo.fromJson({
        ...old.toJson(),
        'revision': revision + 1,
        if (path.endsWith('/edit')) 'title': body['title'],
        if (path.endsWith('/due')) 'dueMs': body['dueMs'],
      });
      return TodoBoard(deleted: [], people: [], items: [saved!]).toJson();
    }
    if (path.endsWith('/edit')) throw StateError('conflict');
    if (path.endsWith('/reopen') || path.endsWith('/complete')) {
      writes++;
      if (switchOnReply) IdentityRepository.sessionRevision.value++;
      final old = saved!;
      final undo = path.endsWith('/reopen');
      expect(body!['requestId'], old.requestId);
      expect(body['revision'], old.revision);
      saved = AssignedTodo.fromJson({
        ...old.toJson(),
        'revision': undo ? 2 : old.revision,
        'senderMs': undo ? 0 : 3000,
        if (undo)
          'history': [
            {
              'revision': 1,
              'senderOperation': 'a',
              'recipientOperation': '',
              'senderMs': 1000,
              'recipientMs': 0,
              'reopenedMs': 2000,
              'reopenedBySender': true,
            },
          ],
      });
    } else if (method == 'POST') {
      sends++;
      saved = AssignedTodo(
        rotated: false,
        hasNext: false,
        history: const [],
        senderOperation: "",
        recipientOperation: "",
        senderMs: 0,
        recipientMs: 0,
        requestId: 'one',
        dueMs: 0,
        revision: 0,
        todo: body!['todo'] as String,
        title: '取件',
        incoming: false,
        name: '阿远',
        accepted: false,
      );
      throw const ApiFailure('network');
    }
    return TodoBoard(
      deleted: deleted,
      people: [Candidate(ref: 'peer', name: recipient)],
      items: [if (visible) ?saved],
    ).toJson();
  }
}

class OfflineRepo extends Fake implements IdentityRepository {
  final transport = LostReply();
  bool fail = false;
  bool eligible = true;
  @override
  Future<T> authenticated<T>(
    Future<T> Function(ApiClient, String) request,
  ) async {
    if (fail) throw const SocketException('offline');
    if (eligible) return request(ApiClient(transport), 'token');
    return TodoBoard(
      deleted: [],
      people: [if (eligible) const Candidate(ref: 'peer', name: '阿远')],
      items: const [],
    ) as T;
  }
}

void main() {
  testWidgets('指派待办整页编辑，私密草稿不会随改期发出，确认改名后使用新版本改期', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    const epoch = MethodChannel('yangyang/epoch');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(epoch, (_) async => dir.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(epoch, null);
      dir.deleteSync(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({});
    final repo = OfflineRepo();
    final record = (await todoRows(
      '禾',
      append: '取件',
      verify: () async => true,
    )).single;
    final due = DateTime(2028, 3, 2, 10).millisecondsSinceEpoch;
    repo.transport
      ..allowEdits = true
      ..saved = AssignedTodo(
        hasNext: false,
        rotated: false,
        history: const [],
        senderOperation: '',
        recipientOperation: '',
        senderMs: 0,
        recipientMs: 0,
        requestId: 'one',
        dueMs: due,
        revision: 1,
        todo: record.id,
        title: '取件',
        incoming: false,
        name: '阿远',
        accepted: false,
      );
    final key = GlobalKey<TodosState>();
    await t.pumpWidget(
      MaterialApp(
        home: Todos(
          key: key,
          clock: () => DateTime(2028, 3, 1),
          owner: '禾',
          repo: repo,
          verify: () async => true,
          detailId: record.id,
        ),
      ),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await tap(find.text('修改记录'));
    await t.enterText(find.byType(TextFormField), '还没确认');
    await tap(find.text('保存私密草稿'));
    expect((await todoDrafts('禾'))[record.id], '还没确认');
    expect(repo.transport.revisions, isEmpty);
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'accepted': true,
      'revision': 2,
    });
    await key.currentState!.refreshBoard();
    await t.pumpAndSettle();
    await tap(find.text('修改记录'));
    expect(find.text('还没确认'), findsOneWidget);
    await tap(find.byTooltip('清除日期'));
    await tap(find.text('保存修改'));
    expect(repo.transport.saved!.title, '取件');
    expect(repo.transport.saved!.dueMs, 0);
    expect(repo.transport.revisions, [2]);
    expect((await todoDrafts('禾'))[record.id], '还没确认');
    await tap(find.text('修改记录'));
    await t.enterText(find.byType(TextFormField), '去驿站取件');
    await tap(find.text('添加日期'));
    await tap(find.text('确定'));
    await tap(find.text('保存修改'));
    expect(repo.transport.revisions, [2, 3, 4]);
    expect(repo.transport.saved!.title, '去驿站取件');
    expect(
      repo.transport.saved!.dueMs,
      DateTime(2028, 3, 1, 18).millisecondsSinceEpoch,
    );
    expect(await todoDrafts('禾'), isEmpty);
    expect(find.text('待办详情'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('响应丢失后只能重试原申请，资格失效不恢复未指派', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    final repo = OfflineRepo();
    final row = (await todoRows(
      '禾',
      append: '取件',
      verify: () async => true,
    )).single;
    var now = DateTime(2027, 1, 1, 23, 59);
    await todoDue(
      '禾',
      row.id,
      DateTime(2027, 1, 2, 0, 1).millisecondsSinceEpoch,
      () async => true,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Todos(
              clock: () => now,
              owner: '禾',
              repo: repo,
              verify: () async => true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('取件'), findsNothing);
    now = DateTime(2027, 1, 2);
    await t.pump(const Duration(minutes: 1));
    expect(find.textContaining('今天到期 ·'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = DateTime(2027, 1, 2, 0, 2);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(find.textContaining('逾期 ·'), findsOneWidget);
    Future<void> tap(String text) async {
      if ((text == '指派负责人' ||
              text.startsWith('删除待办 · ') ||
              text.startsWith('修改内容 · ')) &&
          find.text('取件').evaluate().isNotEmpty &&
          find.byTooltip('修改内容 · 取件').evaluate().isEmpty) {
        await tap('取件');
      }
      final f =
          text.startsWith('完成 · ') ||
              text.startsWith('删除待办 · ') ||
              text.startsWith('修改内容 · ')
          ? find.byTooltip(text)
          : find.text(text);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    Future<void> refresh() async {
      await t.pump(const Duration(minutes: 1));
      await t.pumpAndSettle();
    }

    await refresh();
    await tap('指派负责人');
    repo.fail = true;
    await tap('发送申请给 阿远');
    expect((await todoRows('禾')).single.state, startsWith('retry:peer:'));
    repo.fail = false;
    repo.transport.recipient = '新名称';
    await refresh();
    expect(find.textContaining('重试原申请'), findsNothing);
    expect(find.text('重新确认原负责人和内容'), findsOneWidget);
    expect(repo.transport.sends, 0);
    repo.transport.recipient = '阿远';
    await refresh();
    expect(find.text('重试原申请给 阿远'), findsOneWidget);
    await tap('重试原申请给 阿远');
    expect(repo.transport.sends, 1);
    await refresh();
    expect(find.text('取件 · 待确认 · 阿远'), findsOneWidget);
    expect(find.textContaining('重试原申请'), findsNothing);
    expect(repo.transport.sends, 1);
    expect((await todoRows('禾')).single.state, 'sent');
    final due = DateTime(2027, 1, 2, 0, 1).millisecondsSinceEpoch;
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'accepted': true,
      'senderMs': 1000,
      'dueMs': due,
      'revision': 1,
    });
    await refresh();
    await tap('撤销完成 · 取件');
    expect(find.text('取件 · 负责人 · 阿远'), findsOneWidget);
    expect(find.byTooltip('完成 · 取件'), findsOneWidget);
    expect(find.text('撤销完成 · 取件'), findsNothing);
    expect(find.text('已完成'), findsNothing);
    expect(find.textContaining('逾期 · 2027-01-02 00:01'), findsOneWidget);
    final restored = (await todoRows('禾')).single;
    expect(restored.id, row.id);
    expect(restored.due, due);
    expect(restored.mine, 0);
    repo.fail = true;
    await tap('完成 · 取件');
    final queued = await statusQueue('禾');
    expect(queued, hasLength(1));
    expect(await statusQueue('远'), isEmpty);
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'revision': 3,
      'senderMs': 3000,
    });
    repo.fail = false;
    await refresh();
    await tap('撤销完成 · 取件');
    expect(find.textContaining('请先核对或放弃'), findsOneWidget);
    expect(await statusQueue('禾'), queued);
    expect(repo.transport.saved!.senderMs, 3000);
    await tap('放弃草稿');
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'revision': 2,
      'senderMs': 0,
    });
    await refresh();
    repo.transport.switchOnReply = true;
    await tap('完成 · 取件');
    expect((await todoRows('禾')).single.mine, 0);
    expect(await statusQueue('禾'), hasLength(1));
    expect(await statusQueue('远'), isEmpty);
    repo.transport.switchOnReply = false;
    final originalApp = t.widget<MaterialApp>(find.byType(MaterialApp));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await t.pumpWidget(originalApp);
    await t.pumpAndSettle();
    await refresh();
    await tap('核对上次操作');
    expect(await statusQueue('禾'), isEmpty);
    expect(find.textContaining('撤销于'), findsOneWidget);
    expect(find.text('撤销完成 · 取件'), findsOneWidget);
    expect((await todoRows('禾')).single.mine, 3000);
    repo.fail = true;
    await tap('撤销完成 · 取件');
    final undo = await statusQueue('禾');
    expect(undo, hasLength(1));
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'recipientMs': 4000,
    });
    repo.fail = false;
    await refresh();
    expect(await statusQueue('禾'), undo);
    expect((await todoRows('禾')).single.peer, 4000);
    expect(find.textContaining('待核对 · 撤销'), findsOneWidget);
    final writes = repo.transport.writes;
    repo.transport.visible = false;
    await refresh();
    expect(repo.transport.writes, writes);
    await tap('核对上次操作');
    expect(await statusQueue('禾'), isEmpty);
    expect(repo.transport.saved!.recipientMs, 4000);
    repo.transport.visible = true;
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'recipientMs': 0,
    });
    await refresh();
    await tap('撤销完成 · 取件');
    await tap('修改内容 · 取件');
    await t.enterText(find.byType(TextField).last, '西门约会');
    await tap('保存修改');
    expect((await todoDrafts('禾'))[row.id], '西门约会');
    expect(await todoDrafts('远'), isEmpty);
    expect((await todoRows('禾')).single.title, '取件');
    await refresh();
    final app = t.widget<MaterialApp>(find.byType(MaterialApp));
    await tap('修改内容 · 取件');
    expect(find.text('西门约会'), findsOneWidget);
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    await t.pumpAndSettle();
    expect(find.text('西门约会'), findsNothing);
    expect(find.text('保存修改'), findsNothing);
    expect((await todoRows('禾')).single.title, '取件');
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    await refresh();
    await tap('删除待办 · 取件');
    const confirmDelete = serverRecordsEnabled ? '永久删除' : '移入回收站';
    expect(find.text(confirmDelete), findsOneWidget);
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    await t.pumpAndSettle();
    expect(find.text('取件'), findsNothing);
    expect(find.textContaining('阿远'), findsNothing);
    expect(find.text(confirmDelete), findsNothing);
    await t.pumpWidget(app);
    await t.pumpAndSettle();
    repo.eligible = false;
    await refresh();
    await refresh();
    expect(find.text('指派负责人'), findsNothing);
    expect(find.textContaining('申请暂不可见'), findsOneWidget);
    expect(find.textContaining('重试原申请'), findsNothing);
    repo.eligible = true;
    await refresh();
    await tap('删除待办 · 取件');
    if (!serverRecordsEnabled) {
      await tap('回收站 30 天');
      await t.tap(find.text('回收站 7 天').hitTestable());
      await t.pumpAndSettle();
    } else {
      expect(find.textContaining('回收站'), findsNothing);
    }
    await tap(confirmDelete);
    expect(await todoRows('禾', trash: true), isEmpty);
    await refresh();
    await refresh();
    expect(await todoRows('禾'), isEmpty);
    if (serverRecordsEnabled) {
      expect(await todoRows('禾', trash: true), isEmpty);
      expect((await todoDrafts('禾')).containsKey(row.id), isFalse);
      expect(find.textContaining('回收站'), findsNothing);
      return;
    }
    expect((await todoRows('禾', trash: true)).single.deletedMs, deletedAt);
    expect((await todoDrafts('禾'))[row.id], '西门约会');
    expect((await todoRows('禾', trash: true)).single.trashDays, 7);
    await tap('待办回收站（1）');
    repo.eligible = false;
    await tap('恢复为私人');
    expect(await todoRows('禾'), isEmpty);
    repo.eligible = true;
    await tap('恢复为私人');
    final recovered = (await todoRows('禾')).single;
    expect(recovered.id, isNot(row.id));
    expect(recovered.state, isNull);
    expect((await todoDrafts('禾'))[recovered.id], '西门约会');
    await refresh();
    expect((await todoRows('禾')).single, recovered);

    // A lost rotation response can be recovered without the original card.
    repo.transport.saved = const AssignedTodo(
      rotated: false,
      hasNext: false,
      history: [],
      senderOperation: '',
      recipientOperation: '',
      senderMs: 0,
      recipientMs: 0,
      requestId: 'turn',
      dueMs: 0,
      revision: 0,
      todo: 'next',
      title: '买菜',
      incoming: false,
      name: '阿远',
      accepted: true,
    );
    await refresh();
    expect((await todoRows('禾')).single, recovered);
    repo.transport.saved = AssignedTodo.fromJson({
      ...repo.transport.saved!.toJson(),
      'rotated': true,
    });
    await refresh();
    await refresh();
    expect((await todoRows('禾')).where((r) => r.id == 'next'), hasLength(1));
    expect(find.byTooltip('完成 · 买菜'), findsOneWidget);
    expect(await todoRows('远'), isEmpty);
  });
}
