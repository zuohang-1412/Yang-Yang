import 'dart:convert';
import 'dart:async';

import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/reminders.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/app/yangyang_app.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

import 'accounts.dart';

import 'package:uuid/uuid.dart';
import 'package:yangyang/api/transport.dart';

// Only the recovery leg overrides usage. All other data comes from the local API.
class _LocalTransport extends Transport {
  bool recovered = false;
  Completer<void>? delay;
  final arrived = Completer<void>();
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    final result = await super.send(method, path, body: body, token: token);
    if (delay != null && path.endsWith('/quota/usage')) {
      if (!arrived.isCompleted) arrived.complete();
      await delay!.future;
    }
    if (recovered && path.endsWith('/quota/usage')) {
      return {...result, 'usedBytes': 0};
    }
    return result;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Let iOS finish publishing its initial accessibility state before the test.
  setUpAll(() async {
    await Future<void>.delayed(const Duration(seconds: 2));
  });
  testWidgets('条件草稿与换号', (t) async {
    final local = _LocalTransport();
    addTearDown(local.close);
    final c = ProviderContainer(
      overrides: [
        identityProvider.overrideWithValue(
          IdentityRepository(ApiClient(local), vault),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.listen(identityProvider, (_, _) {});
    final repo = c.read(identityProvider);
    final phone =
        '139${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}';
    await testAccount(repo, phone, '虚构禾');
    final owner = (await repo.diaryOwner())!;

    final transport = Transport();
    addTearDown(transport.close);
    final api = ApiClient(transport);
    final author = await testSession(api, '138${phone.substring(3)}', '虚构远');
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
    const q = CalendarSearch(query: '');
    final mine = (await repo.authenticated((a, t) => a.readCalendar(q, t)))
        .items
        .single
        .selfRef;
    final eventMs = DateTime(2028, 2, 29, 9).millisecondsSinceEpoch;
    Future<void> share(int offset, bool allow) async {
      final h = (await api.readCalendar(q, author.token)).items.single;
      await api.saveCalendar(
        CalendarEdit(
          owner: h.selfRef,
          revision: h.revision,
          books: '私密日历',
          events: [
            Appointment(
              key: 'weekly',
              book: '私密日历',
              title: '周末散步',
              place: '湖边',
              start: eventMs + offset,
              end: eventMs + 3600000,
              day: false,
              first: 60,
              second: 10,
              guests: [if (allow) CalendarRef(ref: mine)],
            ),
          ],
          windows: [],
        ),
        author.token,
      );
    }

    await share(0, true);
    // v0.9.12 had no ends or grant fields.
    await vault.write(
      key: 'reminders.v1.$owner',
      value: jsonEncode({
        'rules': List.generate(3, (_) => ReminderRule()),
        'seen': [],
        'conditions': [0],
      }),
    );
    await t.pumpWidget(
      UncontrolledProviderScope(container: c, child: const YangYangApp()),
    );
    await t.pumpAndSettle();
    final bell = find.byTooltip('提醒与免打扰');
    for (int i = 0; i < 50 && !t.any(bell); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(seconds: 1));
    await t.tap(bell);
    await t.pumpAndSettle();
    for (int i = 0; i < 50 && !t.any(find.textContaining('应用内 · ')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final now = DateTime(2028, 2, 29, 8);
    draftClock = () => now;
    addTearDown(() => draftClock = DateTime.now);
    for (final item in [
      {'kind': '日程', 'starts': '2028-02-29 09:00', 'body': '看花'},
      {'kind': '账目', 'cents': 1234, 'body': '门票'},
    ]) {
      await diaryRows(
        owner,
        append: {
          ...item,
          'author': owner,
          'subject': '自己',
          'date': false,
          'backup': false,
          'time': now.toIso8601String(),
        },
      );
    }
    await t.tap(find.byTooltip('条件草稿'));
    await t.pumpAndSettle();
    Future<void> check(String label, String result) async {
      await t.tap(find.textContaining(label));
      await t.pumpAndSettle();
      await t.tap(find.text('仅本次允许读取并检查'));
      for (int i = 0; i < 80 && !t.any(find.textContaining(result)); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining(result), findsOneWidget);
    }

    await t.tap(find.text('管理自动化'));
    await t.pumpAndSettle();
    await t.tap(find.text('暂停'));
    await t.pumpAndSettle();
    expect(find.text('恢复'), findsOneWidget);
    await t.tap(find.text('恢复'));
    await t.pumpAndSettle();
    Navigator.pop(t.element(find.byType(Scaffold).last));
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    expect(find.text('待确认'), findsNothing);
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    draftClock = () => now.subtract(const Duration(days: 1));
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    for (int i = 0; i < 50 && !t.any(find.text("待确认")); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text("待确认"), findsOneWidget);
    draftClock = () => now;
    await check('早晨 ·', '09:00 看花');
    Future<void> family() async {
      await t.tap(find.text('早晨仅本次核对可见家庭'));
      await t.pumpAndSettle();
      final family = find.textContaining('的获准安排');
      await t.ensureVisible(family);
      await t.pumpAndSettle();
      await t.tap(family);
      await t.pumpAndSettle();
    }

    await family();
    expect(find.textContaining('周末散步'), findsOneWidget);
    await share(0, false);
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(find.textContaining('周末散步'), findsNothing);
    await family();
    expect(find.textContaining('周末散步'), findsNothing);
    await check('月底 ·', '12.34');
    await check('月底 ·', '12.34');
    final limit = (await repo.authenticated((a, t) => a.quotaUsage(t)))
        .limitBytes;
    var sample = 1;
    Future<void> upload(int n) async {
      while (n > 0) {
        final size = n > 6000 ? 6000 : n;
        final result = await repo.authenticated(
          (a, t) => a.uploadSample(
            QuotaUpload(sample: sample++, content: 'x' * size),
            t,
          ),
        );
        expect(result.accepted, isTrue);
        n -= size;
      }
    }

    await upload(limit * 9 ~/ 10);
    await check('空间 ·', '无需提醒');
    await upload(1);
    await t.tap(find.byType(Switch).last);
    for (int i = 0; i < 50 && !t.any(find.text('待确认')); i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('待确认'), findsOneWidget);
    await check('空间 ·', '低于 10%');
    expect(find.text('待确认'), findsNothing);
    Future<void> repoll() async {
      await t.tap(find.byType(Switch).first);
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
    }

    await repoll();
    expect(find.text('待确认'), findsNothing);
    local.recovered = true;
    await repoll();
    expect(find.text('待确认'), findsNothing);
    local.recovered = false;
    await repoll();
    expect(find.text('待确认'), findsOneWidget);
    await check('空间 ·', '低于 10%');
    if (const bool.fromEnvironment('YY_STOP_LOCAL_API')) {
      debugPrint('STOP_LOCAL_912');
      await Future<void>.delayed(const Duration(seconds: 4));
      await check('空间 ·', '无法核实');
      await t.tap(find.text('早晨仅本次核对可见家庭'));
      await t.pumpAndSettle();
      expect(find.textContaining('无法核实'), findsOneWidget);
      await t.tap(find.byType(Switch).at(1));
      for (int i = 0; i < 50 && !t.any(find.text('待确认')); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('待确认'), findsOneWidget);
      await check('月底 ·', '12.34');
    }

    expect(await diaryRows(owner), hasLength(2));
    if (const bool.fromEnvironment('YY_STOP_LOCAL_API')) {
      debugPrint('RESTORE_LOCAL_912');
      await Future<void>.delayed(const Duration(seconds: 6));
    }
    await check('月底 ·', '12.34');
    draftClock = () => DateTime(2028, 3, 1);
    await t.pump(const Duration(seconds: 2));
    expect(find.textContaining('12.34'), findsNothing);
    draftClock = () => now;
    await check('月底 ·', '12.34');
    local.delay = Completer<void>();
    await t.tap(find.textContaining('空间 ·'));
    await t.pumpAndSettle();
    await t.tap(find.text('仅本次允许读取并检查'));
    await local.arrived.future.timeout(const Duration(seconds: 8));
    await t.tap(find.text('管理自动化'));
    await t.pumpAndSettle();
    expect(find.text('执行历史 · 本机'), findsOneWidget);
    await repo.signOut();
    local.delay!.complete();
    await t.pumpAndSettle();
    expect(find.text('执行历史 · 本机'), findsNothing);
    expect(find.textContaining('低于 10%'), findsNothing);
    expect(find.textContaining('12.34'), findsNothing);
    await testAccount(repo, '137${phone.substring(3)}', '虚构苗');
    final other = (await repo.diaryOwner())!;
    expect(other, isNot(owner));
    expect(await diaryRows(other), isEmpty);
    await repo.signOut();
  });
}
