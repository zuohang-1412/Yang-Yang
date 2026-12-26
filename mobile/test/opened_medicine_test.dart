import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/opened_medicine.dart';

void main() {
  test('开封与单独截止日均可缺失，不推算，拒绝倒序、未来开封与无效日期', () {
    const today = '2028-03-01';
    expect(validOpening('', '', today), isTrue);
    expect(validOpening('', '2028-03-02', today), isTrue);
    expect(validOpening('2028-02-29', '', today), isTrue);
    expect(validOpening('2028-03-01', '2028-02-29', today), isFalse);
    expect(validOpening('2028-03-02', '', today), isFalse);
    expect(validOpening('2027-02-29', '', today), isFalse);
  });
  test('按自然月复查，月末截到末日，跨年不漂移', () {
    expect(nextReview('2028-01-31'), '2028-02-29');
    expect(nextReview('2028-12-31'), '2029-01-31');
  });
  test('仅查名称和批号，不搜来源正文', () {
    final row = {'英文名': 'Sample', '别名': '虚构甲', '说明书来源': '隐藏'};
    for (final q in ['abc', '中文', 'saMPle', '甲']) {
      expect(matchesMedicine('中文', 'ABC', row, q), isTrue);
    }
    expect(matchesMedicine('中文', 'ABC', row, '隐藏'), isFalse);
  });
}
