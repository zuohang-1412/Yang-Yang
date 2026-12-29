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
  testWidgets('清单拖动、模板与撤权', (t) async {
    const fixture = int.fromEnvironment('YY_FIXTURE');
    expect(fixture, inInclusiveRange(1000, 9999));
    final link = Transport();
    addTearDown(link.close);
    final api = ApiClient(link);
    final repo = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'board$fixture'),
        iOptions: IOSOptions(
          accountName: 'board$fixture',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    final guest = IdentityRepository(
      api,
      FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'boardGuest$fixture'),
        iOptions: IOSOptions(
          accountName: 'boardGuest$fixture',
          accessibility: KeychainAccessibility.unlocked_this_device,
        ),
      ),
    );
    const cold = bool.fromEnvironment('READ_BACK');
    if (!cold) {
      final suffix = '321$fixture';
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
      expect(h.events, hasLength(2));
      expect(h.events.every((e) => e.guests.isEmpty), isTrue);
      expect((await home(guest)).events, isEmpty);
      expect(
        h.events.singleWhere((e) => e.stage == 2).steps.single.done,
        isTrue,
      );
      return;
    }
    final date = DateTime.now();
    final now = DateTime(
      date.year,
      date.month,
      date.day,
    ).millisecondsSinceEpoch;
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
                end: now + 86400000,
                day: true,
                tag: '出行',
                priority: 2,
                steps: const [BoardStep(label: '带水', done: true)],
                first: 60,
                second: 10,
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
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(f.first), alignment: 0.5);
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

    await waitFor(find.textContaining('全天 '));
    final chooseDate = find.textContaining(' 选日期');
    await tap(chooseDate);
    await tap(find.text('OK'));
    await waitFor(find.textContaining('花园'));
    final original = (await guest.authenticated(
      (a, s) => a.readCalendar(const CalendarSearch(query: '野餐'), s),
    )).items.single.events.single;
    expect(original.day, isTrue);
    expect(original.place, '花园');
    expect(original.first, 60);
    expect(original.second, 10);
    Future<DiscussionView> discussion(
      VisibleAppointment e, [
      bool assign = false,
    ]) => repo.authenticated(
      (a, s) => a.eventDiscussion(
        DiscussionRequest(
          owner: e.owner,
          key: e.key,
          thread: e.thread,
          action: assign ? 'assign' : 'read',
          assignee: assign ? peer : '',
          operation: const Uuid().v4(),
        ),
        s,
      ),
    );
    expect((await discussion(original, true)).lead, peer);
    await tap(find.text('清单与看板'));
    final handle = find.byKey(ValueKey('drag-$key'));
    await waitFor(handle);
    await t.pumpAndSettle();
    final target = find.text('已完成').first;
    await t.drag(handle, t.getCenter(target) - t.getCenter(handle));
    await waitFor(find.textContaining('已完成 ·'));
    final moved = (await home(guest)).events.single;
    expect(moved.key, key);
    expect(moved.thread, original.thread);
    expect(moved.stage, 2);
    expect((await discussion(moved)).lead, peer);
    await tap(find.widgetWithText(ChoiceChip, '待办'));
    expect(handle, findsNothing);
    await tap(find.widgetWithText(ChoiceChip, '全部'));
    await tap(find.text('套用模板'));
    await waitFor(find.textContaining('待办 ·'));
    final fresh = await home(repo);
    final copy = fresh.events.singleWhere((e) => e.key != key);
    expect(copy.guests, isEmpty);
    expect(copy.steps.single.done, isFalse);
    expect(copy.steps.single.label, '带水');
    expect(copy.stage, 0);
    expect(copy.tag, isEmpty);
    expect((await discussion(copy)).lead, h.selfRef);
    expect((await home(guest)).events.single.key, key);
    final before = Calendars(items: [await home(guest)]);
    expect(calendarSignals(before, now - 3600000, 1), hasLength(1));
    expect(calendarSignals(before, now - 600000, 1).toSet(), hasLength(2));
    await repo.authenticated(
      (a, s) => a.saveCalendar(
        CalendarEdit(
          owner: h.selfRef,
          revision: fresh.revision,
          books: fresh.books,
          windows: fresh.windows,
          events: [
            for (final e in fresh.events)
              Appointment.fromJson({
                ...e.toJson(),
                if (e.key == key) ...{
                  'start': now + 172800000,
                  'end': now + 259200000,
                },
              }),
          ],
        ),
        s,
      ),
    );
    final after = Calendars(items: [await home(guest)]);
    expect(after.items.single.events.single.changed, greaterThan(0));
    expect(calendarSignals(after, now - 600000, 1), isEmpty);
    await repo.authenticated(
      (a, s) => a.saveCalendar(
        CalendarEdit(
          owner: h.selfRef,
          revision: fresh.revision + 1,
          books: fresh.books,
          windows: fresh.windows,
          events: [
            for (final e in fresh.events)
              Appointment.fromJson({...e.toJson(), 'guests': []}),
          ],
        ),
        s,
      ),
    );
    expect(
      (await guest.authenticated(
        (a, s) => a.readCalendar(const CalendarSearch(query: '野餐'), s),
      )).items.single.events,
      isEmpty,
    );
    await t.pumpWidget(const SizedBox());
  });
}
