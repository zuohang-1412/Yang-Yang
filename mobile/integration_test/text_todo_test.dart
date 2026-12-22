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
    const marker = 'test.calendar.091';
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
      await tap('共享日历');
      expect(find.textContaining('周末散步'), findsNothing);
      expect(find.textContaining('未确认草稿'), findsNothing);
      expect(find.textContaining('联网重试'), findsOneWidget);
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

    await share(0, true);
    await tap('共享日历');
    expect(find.textContaining('周末散步'), findsOneWidget);
    expect(find.textContaining('私密日历'), findsNothing);
    await tap('周');
    await tap('月');
    await share(60000, true);
    await tap('联网刷新或重试');
    expect(find.textContaining('已改期'), findsOneWidget);
    await share(60000, false);
    await tap('联网刷新或重试');
    expect(find.textContaining('周末散步'), findsNothing);
    await share(0, true);
    await tap('联网刷新或重试');
    expect(find.textContaining('周末散步'), findsOneWidget);
    await repo.authenticated(
      (a, t) async => a.saveCalendar(
        CalendarEdit(
          owner: mine,
          revision: (await repo.authenticated((a, t) => a.readCalendar(q, t)))
              .items
              .single
              .revision,
          books: '家事',
          events: [],
          windows: [],
        ),
        t,
      ),
    );
    await tap('联网刷新或重试');
    await tap('文字转待办');
    Future<void> enter(String label, String value) async {
      final f = find.byKey(ValueKey(label));
      await t.ensureVisible(f);
      await t.enterText(f, value);
      await settle();
    }

    await enter('一句话，例如明早送孩子', '明早送孩子');
    await tap('解析文字');
    await enter('对象称呼（同名请加区分）', '小禾（姐姐）');
    final other = (await api.readCalendar(
      q,
      session.token,
    )).items.single.selfRef;
    await tap('由 家人$n · ${other.substring(0, 5)} 负责');
    await tap('写入 家事');
    await tap('预览待办');
    Future<int> count() async => (await api.readCalendar(
      q,
      session.token,
    )).items.single.events.where((e) => e.title.contains('小禾')).length;
    expect(await count(), 0);
    await tap('确认写入日历');
    expect(await count(), 1);
    await tap('文字转待办');
    await enter('一句话，例如明早送孩子', '未确认草稿');
    await vault.write(key: marker, value: 'restart');
    debugPrint('CALENDAR_ONLINE_OK');
  });
}
