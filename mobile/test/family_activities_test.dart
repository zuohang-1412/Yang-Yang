import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/play_book.dart';

void main() {
  test('只接收正四位年份的日历日', () {
    for (final d in [
      '0000-01-01',
      '-0001-01-01',
      '2024-2-1',
      '2024-02-30',
      '2024-02-29T00:00',
    ]) {
      expect(playDate(d), isNull);
    }
    expect(playDate('2024-02-29'), isNotNull);
  });

  test('六类组合筛选', () {
    expect(ideas.expand((p) => p.tags).toSet(), {
      '语言',
      '律动',
      '拼图',
      '颜色',
      '数字',
      '生活自理',
    });
    expect(ideas.where((p) => p.matches('3–4岁', '徒手', '生活自理')), hasLength(1));
    expect(ideas.where((p) => p.matches('3–4岁', '纸笔', '生活自理')), isEmpty);
  });
  test('收藏与实做、多标签多孩子和回执', () {
    final b = PlayBook();
    const a = 'f/a/x', c = 'f/c/y';
    b.apply('f', {'mark': '洗手小鼓', 'on': true});
    expect(b.visible({a, c}), isEmpty);
    final row = {
      'id': '1',
      'name': '洗手小鼓',
      'day': '2024-02-29',
      'who': [a, c],
    };
    b.apply('f', row);
    b.apply('f', row);
    expect(b.visible({a, c}), hasLength(1));
    expect(b.visible({a}), isEmpty);
    expect(
      () => b.apply('f', {
        ...row,
        'who': [a, 'g/b/z'],
      }),
      throwsFormatException,
    );
    expect(
      () => b.apply('f', {...row, 'day': '2024-02-30'}),
      throwsFormatException,
    );
    expect(
      () => b.apply('f', {
        ...row,
        'who': [a],
      }),
      throwsFormatException,
    );
    b.apply('f', {...row, 'id': '2'});
    b.apply('f', {...row, 'id': '3', 'day': '2024-03-01'});
    expect(b.visible({a, c}).length, 3);
  });
}
