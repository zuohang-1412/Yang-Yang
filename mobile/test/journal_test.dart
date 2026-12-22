import 'package:yangyang/features/offline_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';
import 'package:yangyang/features/family_space.dart';
import 'package:yangyang/features/visibility.dart';

void main() {
  test('同一分钟纯图与同文故事能对应不同编号', () {
    for (final body in ['', '故事']) {
      final row = {
        'id': 'abcd-1',
        'body': body,
        'photo': 'AQID',
        'time': '2026-01-01T10:00:00',
      };
      expect(storyLabel(row), contains('时光照片 #abcd'));
      expect(storyLabel(row), isNot(storyLabel({...row, 'id': 'efgh-2'})));
    }
  });
  test('按发生年月隔离跨年、闰日与月界，兼容旧时间并排除回收站和他家', () {
    const row = <String, dynamic>{
      'kind': '时光日记',
      'journalFamily': 'A',
      'time': '2026-01-01',
      'occurredAt': '2024-02-29T23:59:59',
    };
    const old = {
      'kind': '时光日记',
      'journalFamily': 'A',
      'time': '2024-02-01T00:00:00',
    };
    final active = onDay(
      [
        row,
        old,
        {...row, 'journalFamily': 'B'},
        {...row, 'trashedAt': 'today'},
        {...row, 'occurredAt': '2024-03-01T00:00:00'},
        {...row, 'occurredAt': '2023-02-28'},
        {...row, 'occurredAt': '2023-12-31T23:59:59'},
        {...row, 'occurredAt': '2024-01-01T00:00:00'},
      ].where((r) => inFamily(r, 'A')).toList(),
      null,
    );
    expect(inMonth(active, DateTime.utc(2024, 2)), [row, old]);
    expect(inMonth(active, DateTime.utc(2026, 1)), isEmpty);
    for (final m in [
      DateTime.utc(2023, 2),
      DateTime.utc(2023, 12),
      DateTime.utc(2024, 1),
      DateTime.utc(2024, 3),
    ]) {
      expect(inMonth(active, m), hasLength(1));
    }
  });

  test('旧故事按对象与接收人共同限家，旧日记不接受标记', () {
    const row = {'kind': '时光日记', 'memberKey': 'member:A:child'};
    expect(canTagInFamily(row, 'A'), isTrue);
    expect(canTagInFamily(row, 'B'), isFalse);
    expect(
      canTagInFamily({
        ...row,
        'recipients': [
          {'family': 'B'},
        ],
      }, 'A'),
      isFalse,
    );
    expect(canTagInFamily({'kind': '日记'}, 'A'), isFalse);
    expect(journalPeople(row), isEmpty);
  });
  test('同名按完整成员引用检索，先隔离家庭和回收站，标记不提供权限', () {
    const a = 'member:A:12345678a', b = 'member:A:12345678b';
    final labels = journalLabels({a: '苗苗', b: '苗苗'});
    expect(labels.values.toSet(), {'苗苗 · 12345678a', '苗苗 · 12345678b'});
    final row = <String, dynamic>{
      'kind': '时光日记',
      'journalFamily': 'A',
      'journalPeople': {...labels, 'member:B:x': '无关'},
      'time': '2026-12-22',
      'body': '合影',
    };
    final history = [
      row,
      {...row, 'trashedAt': 'yesterday'},
      {...row, 'journalFamily': 'B'},
    ].where((r) => inFamily(r, 'A')).toList();
    for (final key in [null, a, b]) {
      expect(onDay(history, null, key), [row]);
    }
    expect(onDay(history, null, 'member:B:x'), isEmpty);
    expect(sharedText(row), isNot(contains('苗苗')));
    expect(
      allowed({const Audience('A', 1, '12345678a', '苗苗')}, {}, 'A'),
      isFalse,
    );
  });

  test('返回照片前换号、切家或切回原家均拒绝旧回调', () async {
    final visits = FamilyVisits();
    final ticket = visits.ticket;
    var context = ('a', 'home');
    final current = journalPhotoGuard(
      () => visits.accepts(ticket),
      () => context,
    );
    expect(current(), isTrue);
    final lateResult = Future.microtask(current);
    context = ('b', 'home');
    expect(await lateResult, isFalse);
    context = ('a', 'other');
    expect(current(), isFalse);
    visits.advance();
    context = ('a', 'home');
    expect(current(), isFalse);
  });
  test('纯照片不发送，图文仅分享正文，文字旧记录兼容', () {
    final row = {
      ...offlineFields('时光日记', '', 'original'),
      'body': '',
      'time': '2026',
    };
    expect(row['photo'], 'original');
    expect(() => sharedText(row), throwsStateError);
    row['body'] = '故事';
    expect(sharedText(row), contains('故事'));
    expect(sharedText(row), isNot(contains('original')));
    expect(offlineFields('时光日记', '', null), {'kind': '时光日记'});
  });
  test('时光日记按家庭隔离，个人视角仍可找回作者原文', () {
    const private = {'kind': '时光日记', 'journalFamily': 'A'};
    expect(inFamily(private, 'A'), isTrue);
    expect(inFamily(private, 'B'), isFalse);
    expect(inFamily(private, null), isTrue);
    expect(inFamily({'kind': '时光日记'}, 'A'), isFalse);
    expect(inFamily({...private, 'memberKey': 'member:B:x'}, 'A'), isFalse);
    expect(inFamily({'kind': '日记'}, 'A'), isTrue);
  });
  test('授权变化保留原选范围，不能按旧名单发送', () {
    const person = Audience('A', 1, 'x', '禾');
    final row = {
      'kind': '时光日记',
      'journalFamily': 'A',
      'recipients': [person.json],
      'time': '2026-12-22',
      'occurredAt': '2020-05-20T08:30:00',
    };
    expect(allowed({person}, {person}, 'A'), isTrue);
    expect(allowed({person}, {person}, 'B'), isFalse);
    expect(allowed({person}, {const Audience('A', 2, 'x', '禾')}, 'A'), isFalse);
    expect(allowed({person}, {}, 'A'), isFalse);
    expect(scopeLabel(row), contains('禾'));
    expect(onDay([row], DateTime(2020, 5, 20)), [row]);
    expect(onDay([row], DateTime(2026, 12, 22)), isEmpty);
    expect(
      onDay([
        {...row, 'trashedAt': '2026-12-23'},
      ], null),
      isEmpty,
    );
  });
}
