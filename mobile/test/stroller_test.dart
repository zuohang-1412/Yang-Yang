import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/stroller.dart';

void main() {
  test('按型号和规格更新，缺失与零有别', () {
    final a = Stroller([
      '甲',
      '小',
      '公交',
      '双手',
      '5.010',
      '61',
      '自购',
      '无',
      '转弯方便',
      '30',
    ]);
    expect(a.comparison.last, '30 天');
    expect(a.weight, '5.01 kg');
    expect(a.duration, '1 小时 1 分');
    final b = Stroller(['甲', '大', '', '', '', '0', '', '', '', '']);
    expect(b.weight, '未记录');
    expect(b.duration, '0 小时 0 分');
    expect(Stroller.update([a], b, null), hasLength(2));
    expect(() => Stroller.update([a, b], b, 0), throwsFormatException);
    expect(Stroller.update([a], b, 0).single, b);
  });
  test('拒绝超精度和无效时间', () {
    for (final (w, m) in [
      ('1.0001', '1'),
      ('0', '2'),
      ('NaN', '1'),
      ('1', '-1'),
      ('1', '1.5'),
      ('1', '半年'),
    ]) {
      expect(
        () => Stroller(['甲', '小', '', '', w, m, '', '', '', '']),
        throwsFormatException,
      );
    }
  });
}
