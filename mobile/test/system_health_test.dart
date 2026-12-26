import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/system_sample.dart';

void main() {
  SystemSample item(
    String source,
    int version, {
    int time = 1000,
    double value = 60,
  }) => SystemSample('体重', source, 'abc', time, value, version);
  test('相同来源与编号不重导，更新不回退', () {
    final a = item('A', 1), b = item('A', 2, value: 61);
    expect(a.review([a]), Review.skip);
    expect(b.review([a]), Review.update);
    expect(a.review([b]), Review.skip);
    expect(b.apply([a]).single.value, 61);
    expect(SystemSample.from(b.json).json, b.json);
  });
  test('相近跨来源含手记必须确认，五分钟外分开', () {
    final a = item('手记', 1);
    expect(item('B', 1, time: 301000).review([a]), Review.confirm);
    expect(item('B', 1, time: 301001).review([a]), Review.add);
    expect(item('B', 1).apply([a]), hasLength(2));
  });
  test('错误数据不入库', () {
    expect(
      () => SystemSample.from(item('A', 1).json..['value'] = double.nan),
      throwsFormatException,
    );
  });

  test('同编号按类别分开，发生时间和来源版本不随保存变化', () {
    final a = item('A', 3);
    for (final category in ['步数', '运动距离', '身高']) {
      final s = SystemSample.from(a.json..['category'] = category);
      expect(s.review([a]), Review.add);
      final copy = SystemSample.from(s.stamp().json);
      expect(copy.time, 1000);
      expect(copy.version, 3);
      expect(copy.recorded, greaterThan(copy.time));
    }
    expect(
      () =>
          SystemSample.from(item('A', 1, value: 2.5).json..['category'] = '步数'),
      throwsFormatException,
    );
  });
}
