import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/pickup_conflicts.dart';

void main() {
  test('本人对照排除家人分享、同名另一家和无效时间', () {
    VisibleAppointment event(String owner, int end) => VisibleAppointment(
      key: 'private',
      book: '私人',
      title: '未分享',
      place: '私人地点',
      start: 1,
      end: end,
      day: false,
      first: 0,
      second: 0,
      guests: [],
      owner: owner,
      changed: 0,
    );
    final home = CalendarHome(
      grants: [],
      selfRef: 'me',
      name: '同名小家',
      people: [],
      revision: 1,
      books: '私人',
      events: [
        event('me', 2),
        event('other', 3),
        event('another-home-me', 4),
        event('me', 1),
      ],
      slots: [],
      windows: [],
    );
    expect(ownWindows(home), [(1, 2)]);
  });
  test('接送按约定时刻核对，跨夜包含起点排除终点', () {
    final start = DateTime(2026, 12, 31, 23, 50);
    final end = start.add(const Duration(minutes: 20));
    expect(pickupOverlap(start, start, end), isTrue);
    expect(
      pickupOverlap(
        DateTime.utc(2027).toLocal(),
        DateTime.utc(2026, 12, 31, 23),
        DateTime.utc(2027, 1, 1, 1),
      ),
      isTrue,
    );
    expect(pickupOverlap(end, start, end), isFalse);
    expect(pickupOverlap(start, end, start), isFalse);
  });
}
