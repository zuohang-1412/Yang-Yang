import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'package:yangyang/features/calendar.dart';

import 'sharing_test.dart' show Offline;

class Interrupted extends Transport {
  bool dropPlan = false, loseInvite = false;
  int attempts = 0;
  final actions = <String>[];
  String? operation, payload;
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (path.endsWith('/personal') && (dropPlan || operation != null)) {
      operation ??= body!['operation'] as String;
      if (operation == body!['operation']) {
        actions.add(body['week']['action'] as String);
      }
      if (dropPlan) {
        payload = jsonEncode(body);
        dropPlan = false;
        throw const ApiFailure('network');
      }
    }
    final assignment = path == '/v1/assignments' && method == 'POST';
    if (assignment && ++attempts == 1) throw const ApiFailure('network');
    final response = await super.send(method, path, body: body, token: token);
    if (assignment) throw const ApiFailure('network');
    if (loseInvite &&
        path.endsWith('/invitations') &&
        body?['action'] == 'send') {
      loseInvite = false;
      throw const ApiFailure('network');
    }
    return response;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Allow iOS to publish its initial accessibility state before the test
  // binding records the baseline number of semantics handles.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('共享日历共同周授权', (t) async {
    final n = Platform.isIOS ? 6520 : 6510;
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.calendar.096';
    final cold = await vault.read(key: marker) == 'restart';
    final interrupted = Interrupted();
    final link = cold ? Offline() : interrupted, peer = Transport();
    addTearDown(link.close);
    addTearDown(peer.close);
    final repo = IdentityRepository(ApiClient(link), vault);
    if (!cold) await repo.login('1390000${n + 1}', 'fictional-test-${n + 1}');
    final api = ApiClient(peer);
    Future<void> settle() async {
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final f = find.text(label).first;
      for (var i = 0; i < 4; i++) {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        if (f.hitTestable().evaluate().isNotEmpty) break;
      }
      await t.tap(f.hitTestable());
      await settle();
    }

    await t.pumpWidget(
      ProviderScope(
        overrides: [identityProvider.overrideWithValue(repo)],
        child: const YangYangApp(),
      ),
    );
    await settle();
    await tap('私人日记');
    final list = t.widget<ListView>(find.byType(ListView).last).controller!;
    list.jumpTo(list.position.maxScrollExtent);
    await settle();
    await tap('待办');
    if (cold) {
      await tap('共享日历');
      expect(find.textContaining('周末散步'), findsNothing);
      expect(find.textContaining('未确认草稿'), findsNothing);
      expect(find.textContaining('共同空闲 ·'), findsNothing);
      expect(find.textContaining('个人安排'), findsNothing);
      expect(find.text('确认加入个人日程'), findsNothing);
      final member = (await vault.read(key: '$marker.member'))!;
      final stored = (await repo.pendingOperation(member))!;
      expect(PersonalPlan.fromJson(jsonDecode(stored)).week.owner, member);
      expect(find.textContaining('待核对'), findsWidgets);
      await vault.delete(key: '$marker.member');
      await vault.delete(key: marker);
      await t.pumpWidget(const SizedBox.shrink());
      await settle();
      debugPrint('COMMON_OFFLINE_OK');
      return;
    }
    final session = await api.login(
      PasswordLogin(
        phone: '1390000$n',
        password: 'fictional-test-$n',
        device: Platform.operatingSystem,
      ),
    );
    const q = CalendarSearch(query: '');
    final mine = (await repo.authenticated((a, t) => a.readCalendar(q, t)))
        .items
        .single
        .selfRef;
    final w = commonMonday() + 604800000;
    Future<void> change(String action) async {
      final h = (await api.readCalendar(q, session.token)).items.single;
      expect(
        (await api.commonWeek(
          CommonWeek(
            owner: h.selfRef,
            peer: mine,
            monday: w,
            zone: 'Asia/Shanghai',
            action: action,
            revision: h.revision,
          ),
          session.token,
        )).saved,
        isTrue,
      );
    }

    final partner = (await api.readCalendar(
      q,
      session.token,
    )).items.single.selfRef;
    await change('revoke');
    await tap('共享日历');
    if (await repo.pendingOperation(mine) != null) {
      await tap('找共同空闲时间');
      await tap('按操作编号核对保存结果');
      await tap('找共同空闲时间');
    }
    await tap('找共同空闲时间');
    for (final f in [find.textContaining(' · $partner').first]) {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await settle();
    }
    await tap('后一周');
    final date = DateTime.fromMillisecondsSinceEpoch(
      w + 28800000,
      isUtc: true,
    ).toString().substring(0, 10);
    final week = find.textContaining('$date 至').first;
    await t.ensureVisible(week);
    await t.pumpAndSettle();
    await t.tap(week);
    await settle();
    await tap('同意所选周仅分享忙闲');
    expect(find.textContaining('本人已授权 ·'), findsWidgets);
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    await change('allow');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsWidgets);
    await change('revoke');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsNothing);
    await change('allow');
    await tap('核对共同空闲');
    expect(find.textContaining('共同空闲 ·'), findsWidgets);
    Future<CalendarHome> readMine() async =>
        (await repo.authenticated((a, t) => a.readCalendar(q, t))).items.single;
    final before = await readMine();
    await tap('预览个人日程');
    await tap('取消预览');
    expect((await readMine()).revision, before.revision);
    await tap('预览个人日程');
    await change('revoke');
    await settle();
    final confirm = find.text('确认加入个人日程');
    if (confirm.evaluate().isNotEmpty) {
      await t.ensureVisible(confirm);
      await t.pumpAndSettle();
      if (confirm.evaluate().isNotEmpty) await t.tap(confirm);
      await settle();
    }
    expect((await readMine()).revision, before.revision);
    await change('allow');
    await tap('核对共同空闲');
    final available = await repo.authenticated(
      (a, t) => a.commonWeek(
        CommonWeek(
          owner: mine,
          peer: partner,
          monday: w,
          zone: 'Asia/Shanghai',
          action: 'check',
          revision: before.revision,
        ),
        t,
      ),
    );
    final slot = available.slots.lastWhere((s) => s.end - s.start >= 1800000);
    expect(slot.end - slot.start, greaterThanOrEqualTo(3600000));
    final last = find.text('预览个人日程').last;
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    await t.tap(last);
    await settle();
    await tap('修改候选');
    await tap('+30 分钟');
    await tap('返回预览');
    final other = (await api.readCalendar(q, session.token)).items.single;
    interrupted.dropPlan = true;
    await tap('确认加入个人日程');
    expect(find.textContaining('待核对'), findsWidgets);
    await tap('按操作编号核对保存结果');
    await tap('按原编号重试');
    expect(interrupted.actions, ['confirm', 'probe', 'confirm']);
    final after = await readMine();
    expect(after.events.length, before.events.length + 1);
    expect(after.revision, before.revision + 1);

    expect(
      (await api.readCalendar(q, session.token)).items.single.revision,
      other.revision,
    );
    final added = after.events.singleWhere(
      (e) => !before.events.any((b) => b.key == e.key),
    );
    expect(added.title, '个人安排');
    expect(added.owner, mine);
    expect(added.guests, isEmpty);
    expect(added.start, slot.start + 1800000);
    expect(added.end, slot.start + 3600000);
    expect([added.first, added.second], [0, 0]);
    await repo.planMarker(mine, added.key);
    await tap('联网刷新或重试');
    await tap('按操作编号核对保存结果');
    expect(await repo.pendingOperation(mine), isNull);
    expect((await readMine()).revision, after.revision);
    await tap('邀请家人参与 · 查回执');
    final choice = find.text(
      '个人安排 · ${stamp(added.start)} · 核对 ${session.profile.nickname} · ${session.profile.yangyangId}',
    );
    Future<int> countPending() async => (await api.scheduleInvitations(
      ScheduleRequest(owner: partner, action: 'read', token: ''),
      session.token,
    )).cards.where((c) => c.incoming && c.state == 'pending').length;
    final prior = await countPending();
    Future<void> selectInvite() async {
      await t.ensureVisible(choice);
      await t.pumpAndSettle();
      await t.tap(choice);
      await settle();
    }

    await selectInvite();
    await tap('取消邀请预览');
    expect(await countPending(), prior);
    await selectInvite();
    interrupted.loseInvite = true;
    await tap('确认发送邀请');
    expect(find.textContaining('邀请待核对'), findsWidgets);
    await tap('邀请家人参与 · 查回执');
    expect(await countPending(), prior + 1);
    final incoming =
        (await api.scheduleInvitations(
          ScheduleRequest(owner: partner, action: 'read', token: ''),
          session.token,
        )).cards.lastWhere(
          (c) => c.incoming && c.start == added.start && c.state == 'pending',
        );
    expect(
      (await api.readCalendar(q, session.token)).items.single.revision,
      other.revision,
    );
    await api.scheduleInvitations(
      ScheduleRequest(owner: partner, action: 'accept', token: incoming.token),
      session.token,
    );
    await tap('邀请家人参与 · 查回执');
    expect(find.textContaining('已接受 ·'), findsWidgets);
    expect(
      (await api.readCalendar(q, session.token)).items.single.revision,
      other.revision + 1,
    );
    await tap('收起共享日历');
    final task = '取件${DateTime.now().millisecondsSinceEpoch}';
    await t.enterText(find.byType(TextField).first, task);
    await tap('保存待办');
    await tap('开启本次指派同步');
    await tap('指派负责人');
    final recipient = (await repo.authenticated((a, t) => a.todoBoard(t)))
        .people
        .singleWhere((p) => p.ref == partner)
        .name;
    await tap('发送申请给 $recipient');
    expect(find.textContaining('指派结果待核对'), findsWidgets);
    await tap('开启本次指派同步');
    await tap('重试原申请给 $recipient');
    final row = (await api.todoBoard(session.token)).items
        .singleWhere((r) => r.title == task);
    await api.acceptTodo(
      AcceptTodo(revision: row.revision, requestId: row.requestId),
      session.token,
    );
    await tap('开启本次指派同步');
    await tap('刷新指派');
    expect(find.text('$task · 负责人 · $recipient'), findsOneWidget);
    expect(find.textContaining('重试原申请'), findsNothing);
    final original = (await repo.authenticated((a, t) => a.todoBoard(t))).items
        .singleWhere((r) => r.todo == row.todo);
    expect(original.requestId, row.requestId);
    expect(original.accepted, isTrue);
    expect(interrupted.attempts, 2);
    debugPrint('F09_RESULT_OK');
    await repo.planMarker(mine, interrupted.payload!);
    await vault.write(key: '$marker.member', value: mine);
    await vault.write(key: marker, value: 'restart');
    await t.pumpWidget(const SizedBox.shrink());
    await settle();
    debugPrint('COMMON_ONLINE_OK');
  });
}
