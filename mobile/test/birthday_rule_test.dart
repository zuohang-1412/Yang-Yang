import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/birthday_rule.dart';

void main() {
  test('只解析完整的个人提醒指令', () {
    expect(parseLead('生日提前 30 天提醒我'), 30);
    expect(parseLead('生日提前30天提醒我，直接发给全家'), isNull);
  });
  test('跨年及期限', () {
    final now = DateTime(2026, 12, 20);
    expect(nextBirthdayAlert(now, '0119', 30, 9), DateTime(2026, 12, 20, 9));
    expect(inTerm(now, '20261219'), isFalse);
    expect(inTerm(now, '20261220'), isTrue);
  });

  test('平年按 2 月 28 日，闰年按 29 日，无效日期拒绝', () {
    expect(
      nextBirthdayAlert(DateTime(2027), '0229', 1, 9),
      DateTime(2027, 2, 27, 9),
    );
    expect(
      nextBirthdayAlert(DateTime(2028), '0229', 1, 9),
      DateTime(2028, 2, 28, 9),
    );
    expect(
      () => nextBirthdayAlert(DateTime(2027), '0230', 1, 9),
      throwsFormatException,
    );
  });
  test('同一当地日期整点跨时区不改变收据，换账号或规则隔离', () {
    const rule = (md: '0229', days: 1, hour: 9, end: '20300101');
    final local = DateTime(2027, 2, 27, 9);
    final key = birthdayReceipt('a', rule, local);
    expect(key, 'a/0229/1/9/20270227');
    expect(birthdayReceipt('a', rule, DateTime.utc(2027, 2, 27, 9)), key);
    expect(birthdayReceipt('b', rule, local), isNot(key));
    expect(
      birthdayReceipt('a', (
        md: '0229',
        days: 1,
        hour: 10,
        end: rule.end,
      ), local),
      isNot(key),
    );
  });
}
