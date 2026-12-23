import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/timeline.dart';

void main() {
  test('跨年按发生时间，同名不同家，删除、隐藏和换号不显示', () {
    Map<String, dynamic> row(String id, String family, String day) => {
      'author': 'a',
      'memberKey': 'member:$family:m',
      'subject': '禾',
      'body': id,
      'id': id,
      'kind': '时光日记',
      'occurredAt': day,
      'time': '2026-09-01',
    };
    final items = localMoments('a', [
      row('old', 'h1', '2024-12-31'),
      row('new', 'h2', '2025-01-01'),
      row('hidden', 'h1', '2024-12-31'),
      row('deleted', 'h1', '2024-12-31')..['trashedAt'] = 'x',
      row('other', 'h1', '2024-12-31')..['author'] = 'b',
    ], (id) => id == 'hidden').toList()..sort(compareMoments);
    expect(items.map((e) => e.title), ['new', 'old']);
    expect(items.map((e) => e.person).toSet(), hasLength(2));
  });

  test('同一篇影像只显示一次，标签不跨家，健康与日程保留来源日期', () {
    final base = {'author': 'a', 'subject': '自己', 'time': '2023-12-31'};
    final items = localMoments('a', [
      {
        ...base,
        'id': 'one',
        'kind': '时光日记',
        'journalFamily': 'h1',
        'journalPeople': {'member:h1:m': '小禾', 'member:h2:m': '另一个小禾'},
        'video': 'digest',
        'body': '虚构回忆',
      },
      {...base, 'id': 'two', 'kind': '健康', 'temperature': 36.5},
      {
        ...base,
        'id': 'three',
        'kind': '日程',
        'starts': '2024-01-01 09:00',
        'body': '虚构出发',
      },
      {...base, 'id': 'four', 'kind': '账目'},
    ], (_) => false).toList();
    expect(items.map((e) => e.kind), ['视频', '健康', '重要事件']);
    expect(items.first.tags, {'member:h1:m': '小禾'});
    expect(items[1].title, '体温 36.5 ℃');
    expect(items.last.day, '2024-01-01');
  });
}
