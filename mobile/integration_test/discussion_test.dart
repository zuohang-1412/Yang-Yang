import 'dart:io';

import 'package:yangyang/features/reminders.dart'
    show alerts, ReminderBell, ReminderRule, vault, fingerprint;
import 'package:flutter/services.dart';

import 'dart:convert';

import 'accounts.dart';

import 'package:yangyang/features/calendar.dart';
import 'package:uuid/uuid.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('事项讨论、附图、负责人和撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    final link = Transport();
    addTearDown(link.close);
    final api = ApiClient(link);
    final repo = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'discussion$fixture'),
        iOptions: IOSOptions(
          accountName: 'discussion$fixture',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final guest = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'guest$fixture'),
        iOptions: IOSOptions(
          accountName: 'guest$fixture',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) {
      final suffix = '320$fixture';
      final owner = (await testAccount(
        repo,
        '139${suffix}1',
        '虚构禾',
      )).profile.yangyangId;
      await testAccount(guest, '139${suffix}2', '虚构小雨');
      if ((await guest.authenticated((a, s) => a.myFamilies(s)))
          .items
          .isEmpty) {
        final invitation = await guest.authenticated(
          (a, s) => a.invitePartner(
            PartnerRequest(
              yangyangId: owner,
              requestId: const Uuid().v4(),
              intent: 'new_family',
            ),
            s,
          ),
        );
        await repo.authenticated(
          (a, s) => a.acceptPartner(
            InvitationAction(invitationId: invitation.invitationId),
            s,
          ),
        );
      }
    }
    Future<CalendarHome> home(IdentityRepository r) async =>
        (await r.authenticated(
          (a, s) => a.readCalendar(const CalendarSearch(query: ''), s),
        )).items.first;
    final h = await home(repo), peer = (await home(guest)).selfRef;
    if (cold) {
      expect(h.events.single.title, '虚构野餐');
      expect(h.events.single.guests, isEmpty);
      expect((await home(guest)).events, isEmpty);
      final event = h.events.single;
      final fresh = await repo.authenticated(
        (a, s) => a.eventDiscussion(
          DiscussionRequest(
            owner: event.owner,
            key: event.key,
            thread: event.thread,
          ),
          s,
        ),
      );
      expect(fresh.lines, isEmpty);
      expect(fresh.lead, h.selfRef);
      return;
    }
    var now = DateTime.now().millisecondsSinceEpoch;
    final key = const Uuid().v4();
    Future<void> save(bool invite) async {
      final current = await home(repo);
      await repo.authenticated(
        (a, s) => a.saveCalendar(
          CalendarEdit(
            owner: h.selfRef,
            revision: current.revision,
            books: '家庭',
            windows: const [],
            events: [
              Appointment(
                key: key,
                book: '家庭',
                title: '虚构野餐',
                place: '花园',
                start: now,
                end: now + 3600000,
                day: false,
                first: 0,
                second: 0,
                guests: [if (invite) CalendarRef(ref: peer)],
              ),
            ],
          ),
          s,
        ),
      );
    }

    await save(true);
    Future<void> waitFor(Finder f) async {
      for (var i = 0; i < 80 && f.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 150));
      }
      expect(f, findsWidgets);
    }

    Future<void> tap(Finder f) async {
      await waitFor(f);
      await t.ensureVisible(f.first);
      await t.pumpAndSettle();
      await t.tap(f.first);
      await t.pumpAndSettle();
    }

    final id = await repo.diaryOwner();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(
              repo: repo,
              verify: () async => await repo.diaryOwner() == id,
              initiallyOpen: true,
            ),
          ),
        ),
      ),
    );
    await tap(find.byTooltip('事项讨论'));
    await tap(find.textContaining('交给'));
    await waitFor(find.text('负责人 · 虚构小雨'));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('yangyang/reminders');
    messenger.setMockMethodCallHandler(
      channel,
      (c) async => c.method == 'journalPhoto'
          ? base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
            )
          : null,
    );
    await t.enterText(find.byType(TextField).first, '带上餐垫');
    await tap(find.text('附图'));
    await waitFor(find.text('移除附图'));
    messenger.setMockMethodCallHandler(channel, null);
    await tap(find.text('发送评论'));
    await waitFor(find.text('查看附图'));
    final other = await home(guest);
    expect(other.events.single.notice, isNotEmpty);
    final gid = await guest.diaryOwner();
    Future<void> bell(bool expected) async {
      if (!Platform.isAndroid || !const bool.fromEnvironment('TEST_BELL')) {
        return;
      }
      expect(await alerts.invokeMethod<bool>('authorized'), isTrue);
      final key = 'reminders.v1.$gid';
      final rules = [
        ReminderRule()
          ..enabled = true
          ..start = 0
          ..end = 0,
        ReminderRule(),
        ReminderRule(),
      ];
      await vault.write(
        key: key,
        value: jsonEncode({'rules': rules, 'seen': []}),
      );
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          home: Scaffold(body: ReminderBell(gid!, guest)),
        ),
      );
      await t.pumpAndSettle();
      await Future<void>.delayed(const Duration(seconds: 7));
      await t.pumpAndSettle();
      final seen = jsonDecode((await vault.read(key: key))!)['seen'] as List;
      final notice = calendarSignals(Calendars(items: [other]), 0, 0).single;
      expect(seen.contains(fingerprint('0:$notice')), expected);
      await t.pumpWidget(const SizedBox());
      await vault.delete(key: key);
    }

    await bell(true);

    await t.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: EventDiscussion(
          home: other,
          event: other.events.single,
          repo: guest,
          verify: () async => await guest.diaryOwner() == gid,
        ),
      ),
    );
    await waitFor(find.text('带上餐垫'));
    if (const bool.fromEnvironment('LOCK_TEST')) {
      Future<void> select(String label) async {
        if (find.text(label).evaluate().isEmpty) {
          await tap(find.text('锁屏与手表快捷入口'));
        }
        await tap(find.text(label));
        debugPrint('SYSTEM_WAIT $label');
      }

      Future<void> waitSystem(bool Function() ready) async {
        for (var i = 0; i < 300 && !ready(); i++) {
          await t.pump(const Duration(milliseconds: 200));
        }
        expect(ready(), isTrue);
      }

      now = DateTime.now().add(const Duration(days: 3)).millisecondsSinceEpoch;
      await save(true);
      await select('倒数日');
      await waitSystem(() => find.text('还有 3 天').evaluate().isNotEmpty);
      debugPrint('DAY_OK');
      await select('照片 · 第 1 条');
      await waitSystem(() => find.byType(RawImage).evaluate().isNotEmpty);
      debugPrint('PHOTO_OK');
      await select('快捷记录');
      await waitSystem(
        () =>
            find.byType(TextField).evaluate().isNotEmpty &&
            t
                .widget<TextField>(find.byType(TextField).first)
                .focusNode!
                .hasFocus,
      );
      debugPrint('RECORD_OK');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await select('照片 · 第 1 条');
      await waitFor(find.textContaining('已请求系统显示'));
      await save(false);
      await waitFor(find.textContaining('无法打开讨论'));
      expect(find.text('带上餐垫'), findsNothing);
      expect(find.byType(RawImage), findsNothing);
      expect((await home(guest)).events, isEmpty);
      debugPrint('REVOKED_OK');
      return;
    }
    await tap(find.text('查看附图'));
    await waitFor(find.byType(RawImage));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.byType(RawImage), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await tap(find.text('查看附图'));
    await waitFor(find.byType(RawImage));
    await save(false);
    await waitFor(find.textContaining('无法打开讨论'));
    expect(find.text('带上餐垫'), findsNothing);
    expect(find.byType(RawImage), findsNothing);
    expect((await home(guest)).events, isEmpty);
    await bell(false);
    await t.pumpWidget(const SizedBox());
  });
}
