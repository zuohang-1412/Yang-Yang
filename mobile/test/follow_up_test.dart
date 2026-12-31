import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/follow_up.dart';

void main() {
  test('自然半年，月末与闰日', () {
    for (final pair in {
      '2023-08-31': '2024-02-29',
      '2024-08-31': '2025-02-28',
      '2024-02-29': '2024-08-29',
      '2024-03-31': '2024-09-30',
    }.entries) {
      expect(halfYear(day(pair.key)), day(pair.value));
    }
    expect(() => day('2025-02-29'), throwsFormatException);
  });
  test('同名不同型号规格与换新分列，初评及其披露不变', () {
    final now = day('2025-03-01');
    ReviewEvent event(
      String date, {
      String batch = '旧',
      String spec = '小',
      String model = 'A',
      String type = '首购',
      String benefit = '自购',
    }) => ReviewEvent(
      ['童车', model, spec, batch],
      type,
      date,
      '孩子家庭订单 /private/a',
      benefit,
      type == '单次使用' ? 4 : null,
    );
    final first = event('2024-08-31');
    final book = ReviewBook('[]', now);
    for (final e in [
      first,
      event('2024-08-31', spec: '大'),
      event('2024-08-31', model: 'B'),
      event('2024-10-01', batch: '新'),
    ]) {
      book.add(e);
    }
    for (final bad in [
      first,
      event('2025-02-27', type: '半年追评'),
      event('2025-03-02', type: '半年追评'),
      event('2025-02-28', type: '半年追评', batch: '新'),
      event('2025-02-28', benefit: '', type: '半年追评'),
    ]) {
      expect(() => book.add(bad), throwsFormatException);
    }
    book.add(event('2025-02-28', type: '半年追评', benefit: '赠送'));
    final score = event('2025-03-01', type: '单次使用');
    book.add(score);
    final earlier = ReviewBook(book.raw, day("2025-02-28"));
    expect(earlier.raw, book.raw);
    expect(() => earlier.add(score), throwsFormatException);
    final twice = ReviewBook(book.raw, now)..add(score);
    expect(twice.events.length, book.events.length + 1);
    final restored = ReviewBook(book.raw, now);
    expect(restored.events.first.json, first.json);
    expect(restored.events[3].item.last, '新');
    expect(jsonDecode(restored.draft(first)), {
      '商品': '童车',
      '型号': 'A',
      '规格': '小',
      '记录': [
        {'感受': '继续观察', '阶段': '首购', '利益': '自购'},
        {'感受': '继续观察', '阶段': '半年追评', '利益': '赠送'},
        {'感受': '继续观察', '阶段': '单次使用', '利益': '自购', '评分': 4},
      ],
    });
    final polluted = {...first.json, 'orderId': 'private-key'};
    expect(
      () => ReviewBook(jsonEncode([polluted]), now),
      throwsFormatException,
    );
    expect(() => ReviewBook('[{}]', now), throwsFormatException);
    final frozen = restored.draft(first);
    restored.add(event('2025-03-01', type: '半年追评'));
    expect(restored.draft(first, through: restored.events[5]), frozen);
    expect(restored.draft(first), isNot(frozen));
    for (final score in [null, 0, 6]) {
      expect(
        () => restored.add(
          ReviewEvent(first.item, '单次使用', '2025-03-01', '观察', '自购', score),
        ),
        throwsFormatException,
      );
    }
  });
}
