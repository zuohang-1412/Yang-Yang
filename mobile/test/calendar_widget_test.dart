import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/api/transport.dart';
import 'package:yangyang/features/identity/data/identity_repository.dart';
import 'package:yangyang/features/calendar.dart';

class CalendarTransport extends Transport {
  int revision = 0;
  CalendarEdit? saved;
  bool offline = false;
  String query = '';
  @override
  Future<Map<String, dynamic>> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? token,
  }) async {
    if (offline) throw const ApiFailure('network');
    if (path.endsWith('/save')) {
      saved = CalendarEdit.fromJson(body!);
      revision++;
      return {};
    }
    query = body!['query'];
    return Calendars(
      items: [
        for (final ref in ['first', 'other'])
          CalendarHome(
            selfRef: ref,
            name: '家',
            people: [
              CalendarMember(ref: ref, name: '禾'),
              const CalendarMember(ref: 'guest', name: '远'),
            ],
            revision: revision,
            books: '家事\n工作',
            events: [
              if (query.isEmpty)
                VisibleAppointment(
                  key: 'hidden',
                  book: '工作',
                  title: '会议',
                  place: '',
                  start: 1800000000000,
                  end: 1800003600000,
                  day: false,
                  first: 0,
                  second: 0,
                  guests: [],
                  owner: ref,
                  changed: 0,
                ),
            ],
            slots: [],
            windows: [
              const Slot(
                ref: 'guest',
                start: 1800000000000,
                end: 1800003600000,
              ),
            ],
          ),
      ],
    ).toJson();
  }
}

void main() {
  testWidgets('断线恢复核对编辑版本，切家清搜索', (t) async {
    FlutterSecureStorage.setMockInitialValues({
      IdentityRepository.sessionKey: 'test',
    });
    final transport = CalendarTransport();
    addTearDown(transport.close);
    final repo = IdentityRepository(
      ApiClient(transport),
      const FlutterSecureStorage(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SharedCalendar(repo: repo, verify: () async => true),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final f = find.text(label).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap('共享日历');
    await tap('管理日历与事项');
    await t.enterText(find.byType(TextField).at(2), '旧草稿');
    transport.offline = true;
    await tap('联网刷新或重试');
    expect(find.text('旧草稿'), findsNothing);
    transport.offline = false;
    transport.revision++;
    await tap('联网刷新或重试');
    expect(find.textContaining('旧表单'), findsOneWidget);
    await tap('管理日历与事项');
    expect(find.text('旧草稿'), findsNothing);
    await t.enterText(find.byType(TextField).first, '隐藏');
    await tap('搜索');
    expect(transport.query, '隐藏');
    expect(find.text('管理日历与事项'), findsNothing);
    await tap('家 · other');
    expect(transport.query, '');
    expect(find.text('隐藏'), findsNothing);

    await tap('管理日历与事项');
    await tap('家事');
    await t.enterText(find.byType(TextField).at(2), '散步');
    await t.enterText(find.byType(TextField).at(3), '湖边');
    await t.enterText(find.byType(TextField).at(4), '2028-02-29');
    await tap('全天（按创建地当天）');
    for (final f in [
      find.text('提前60分').first,
      find.text('提前10分').last,
      find.text('远 · guest').last,
    ]) {
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }
    await tap('保存事项');
    final payload = transport.saved!;
    expect(payload.owner, 'other');
    expect(payload.books, '家事\n工作');
    expect(payload.events.first.title, '会议');
    expect(payload.windows.single.ref, 'guest');
    final e = payload.events.last;
    expect(
      (e.book, e.day, e.place, e.first, e.second, e.guests.single.ref),
      ('家事', true, '湖边', 60, 10, 'guest'),
    );
    expect(e.start, DateTime(2028, 2, 29).millisecondsSinceEpoch);
    expect(e.end, DateTime(2028, 3).millisecondsSinceEpoch);
  });
}
