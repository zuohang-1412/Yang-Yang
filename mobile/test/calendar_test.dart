import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/calendar.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/reminders.dart';

void main() {
  test('文字待办按本地自然日解析，矛盾时留空', () {
    final now = DateTime(2027, 12, 31, 23, 59);
    expect(parseTodo('明早送孩子', now), ('2028-01-01 08:00', '送孩子'));
    expect(parseTodo('明早7点30分送孩子', now), ('2028-01-01 07:30', '送孩子'));
    expect(parseTodo('后天下午3点半买菜', now), ('2028-01-02 15:30', '买菜'));
    for (final text in [
      '明早和后天',
      '明早下午',
      '明天25:00开会',
      '买菜',
      '2027-02-29 12:00吃饭',
    ]) {
      expect(parseTodo(text, now), ('', text));
    }
  });
  test('跨日、跨月、本地周和时区', () {
    final d = DateTime.parse('2027-01-01T00:30:00+08:00');
    expect(d, DateTime.utc(2026, 12, 31, 16, 30));
    expect(calendarRange(DateTime(2027, 1, 1), '周'), (
      DateTime(2026, 12, 28),
      DateTime(2027, 1, 4),
    ));
    expect(calendarRange(DateTime(2028, 2, 29), '月').$2, DateTime(2028, 3));
  });
  test('两次到期按新时间去重，撤回不再命中，静默和关闭', () async {
    const t = 1800000000000;
    Calendars data(int start) => Calendars(
      items: [
        CalendarHome(
          grants: const [],
          selfRef: 'b',
          name: '家',
          people: [],
          revision: 0,
          books: '',
          events: [
            if (start > 0)
              VisibleAppointment(
                key: '1',
                book: '',
                title: '私密',
                place: '地点',
                start: start,
                end: start + 60000,
                day: false,
                first: 60,
                second: 10,
                guests: [],
                owner: 'a',
                changed: 2,
              ),
          ],
          slots: [],
          windows: [],
        ),
      ],
    );
    final early = calendarSignals(data(t), t - 3600000, 1);
    expect(early, hasLength(1));
    expect(
      calendarSignals(data(t), t - 600000, 1).toSet().difference(early.toSet()),
      hasLength(1),
    );
    expect(calendarSignals(data(t + 86400000), t - 600000, 1), isEmpty);
    expect(calendarSignals(data(t), t, 1), isEmpty);
    expect(calendarSignals(data(0), t - 600000, 1), isEmpty);
    expect(calendarSignals(data(t), t, 0).single, 'change:b:a:1:2');
    for (final updated in [data(0), data(t + 86400000)]) {
      final seen = <String>{};
      final fresh = early.map(fingerprint).toSet();
      final sent = await deliverReminder(
        seen: seen,
        fresh: fresh,
        save: () async => true,
        verify: () async => calendarSignals(
          updated,
          t - 3600000,
          1,
        ).map(fingerprint).any(fresh.contains),
        allowed: () => true,
        show: () async => fail('失效提醒不得投递'),
      );
      expect(sent, false);
      expect(seen, isEmpty);
    }
    final r = ReminderRule();
    expect(r.allows(720), false);
    r.enabled = true;
    expect(r.allows(720), true);
    expect(r.allows(1380), false);
  });
}
