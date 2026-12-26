import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/children/presentation/measurement_age.dart';

void main() {
  test('保留实测偏移当地日，资料日期按设备自然日', () {
    expect(measurementDay('2025-01-01T00:01:00+14:00 99 cm'), '2025-01-01');
    expect(measurementDay('2025-01-01T23:59:00-10:00 99 cm'), '2025-01-01');
    final now = DateTime(2025, 1, 1, 0, 1);
    String? check(String date) => corrected(
      '2024-02-29',
      '2024-04-01',
      '记录',
      date,
      '2025-01-01',
      now: now,
    );
    expect(check('2025-01-01'), '9个月0天');
    expect(check('2025-01-02'), isNull);
  });

  test('月末按原生日截短，闰日与补录按实测日', () {
    expect(ageAt('2024-01-31', '2024-02-29'), '1个月0天');
    expect(ageAt('2024-01-31', '2024-03-30'), '1个月30天');
    expect(ageAt('2024-02-29', '2025-02-28'), '12个月0天');
    expect(ageAt('2025-02-29', '2025-03-01'), isNull);
    expect(ageAt('2025-03-02', '2025-03-01'), isNull);
  });
  test('矫正仅限核对完整且实足两岁前', () {
    String? check(
      String due, {
      String source = '出院记录',
      String date = '2024-03-01',
      String day = '2025-01-01',
    }) => corrected('2024-02-29', due, source, date, day);
    expect(check('2024-04-01'), '9个月0天');
    expect(check('2024-04-01', source: ' '), isNull);
    expect(check('2024-04-01', date: '2024-02-30'), isNull);
    expect(check('2024-04-01', day: '2026-02-28'), isNull);
    expect(check('2024-03-21'), isNull);
    expect(check('2024-03-22', day: '2024-03-22'), '0个月0天');
    expect(check('2024-03-22', day: '2024-03-21'), isNull);
    expect(check('2024-12-05'), isNull);
    expect(check('2024-03-01'), isNull);
    expect(check('2025-02-01'), isNull);
  });
}
