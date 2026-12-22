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

import 'sharing_test.dart' show Offline;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('日记待办入口核对共享、改期、撤回', (t) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    final n = Platform.isIOS ? 6520 : 6510;
    const vault = FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
    );
    const marker = 'test.calendar.092';
    final cold = await vault.read(key: marker) == 'restart';
    final link = cold ? Offline() : Transport(), peer = Transport();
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
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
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
      await tap('今天');
      expect(find.textContaining('周末散步'), findsNothing);
      expect(find.textContaining('未确认草稿'), findsNothing);
      expect(find.textContaining('无法核实来源'), findsOneWidget);
      await vault.delete(key: marker);
      debugPrint('CALENDAR_OFFLINE_OK');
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
    final now = DateTime.now().millisecondsSinceEpoch;
    Future<void> share(int offset, bool allow) async {
      final h = (await api.readCalendar(q, session.token)).items.single;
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
              start: now + offset,
              end: now + 3600000,
              day: false,
              first: 60,
              second: 10,
              guests: [if (allow) CalendarRef(ref: mine)],
            ),
          ],
          windows: [],
        ),
        session.token,
      );
    }

    final h = (await repo.authenticated((a, t) => a.readCalendar(q, t)))
        .items
        .single;
    final original = [
      for (final e in h.events)
        if (e.owner == mine && e.key != 'weekly')
          Appointment.fromJson(e.toJson()),
    ];
    Future<void> own(bool add) async {
      final x = (await repo.authenticated((a, t) => a.readCalendar(q, t)))
          .items
          .single;
      await repo.authenticated(
        (a, t) => a.saveCalendar(
          CalendarEdit(
            owner: mine,
            revision: x.revision,
            books: x.books,
            windows: x.windows,
            events: [
              ...original,
              if (add)
                Appointment(
                  key: 'weekly',
                  book: '家事',
                  title: '周末散步',
                  place: '山边',
                  start: now,
                  end: now + 1800000,
                  day: false,
                  first: 0,
                  second: 0,
                  guests: [],
                ),
            ],
          ),
          t,
        ),
      );
    }

    await own(true);
    await share(0, true);
    await tap('今天');
    if (find.text('恢复冲突提示').evaluate().isNotEmpty) await tap('恢复冲突提示');
    Future<void> select() async {
      for (final i in [0, 1]) {
        final f = find.text('周末散步').at(i);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await settle();
      }
      await tap('查看冲突建议');
      expect(find.textContaining('两项安排时间重叠'), findsOneWidget);
    }

    await select();
    await tap('回查来源 1');
    expect(find.textContaining('原日程'), findsOneWidget);
    await tap('回查来源 2');
    expect(find.textContaining('原日程'), findsOneWidget);
    await share(60000, true);
    await tap('重新核对来源');
    expect(find.textContaining('两项安排时间重叠'), findsNothing);
    await select();
    await share(0, false);
    await tap('回查来源 1');
    expect(find.text('周末散步'), findsOneWidget);
    expect(find.textContaining('湖边'), findsNothing);
    await tap('暂缓一小时');
    await tap('恢复冲突提示');
    await tap('关闭此类提示');
    await tap('收起今天');
    await tap('今天');
    await tap('恢复冲突提示');
    await own(false);
    await share(0, true);

    await vault.write(key: marker, value: 'restart');
    debugPrint('CALENDAR_ONLINE_OK');
  });
}
