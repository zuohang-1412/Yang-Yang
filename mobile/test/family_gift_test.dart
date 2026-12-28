import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/family_gift.dart';

void main() {
  test('按原作年份排序，保留同日各件，手动顺序不变', () {
    final dates = ['2025-03-12', '2023-04-01', '2023-04-01'];
    final groups = giftYears(dates, (date) => date);
    expect(groups.keys, ['2023', '2025']);
    expect(groups['2023'], hasLength(2));
    expect(dates.first, '2025-03-12');
  });
  test('排除空白、伪造录音、缺测和倒置的日期', () {
    expect(validGiftText('家书', '   '), isFalse);
    expect(validGiftText('成长里程碑', '第一次自己骑车'), isTrue);
    expect(validGiftText('身高体重变化', '120'), isFalse);
    expect(validGiftText('身高体重变化', '120/24 → 127/26'), isTrue);
    expect(validGiftText('语音', base64Encode([0])), isFalse);
  });
}
