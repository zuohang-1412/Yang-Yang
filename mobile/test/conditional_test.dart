import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/conditional.dart';

void main() {
  final leap = DateTime(2028, 2, 29, 6);
  test('早晨同日去重，窗口外不补发', () {
    expect(conditionKey(0, leap), isNotNull);
    expect(
      conditionKey(0, leap),
      conditionKey(0, DateTime(2028, 2, 29, 11, 59)),
    );
    for (final hour in [5, 12, 23]) {
      expect(conditionKey(0, DateTime(2028, 2, 29, hour)), isNull);
    }
  });
  test('仅最后一天按月触发', () {
    for (final last in [
      leap,
      DateTime(2027, 2, 28),
      DateTime(2027, 4, 30),
      DateTime(2027, 12, 31),
    ]) {
      expect(conditionKey(1, last), isNotNull);
      expect(
        conditionKey(1, DateTime(last.year, last.month, last.day - 1)),
        isNull,
      );
      expect(
        conditionKey(1, DateTime(last.year, last.month, last.day + 1)),
        isNull,
      );
    }
  });
  test('容量缺失、错误、零用量、边界及满额', () {
    expect(conditionKey(2, leap), isNull);
    for (final (u, l) in [(-1, 100), (0, 0), (1, -1)]) {
      expect(conditionKey(2, leap, used: u, limit: l), isNull);
      expect(spaceNotice(u, l), contains('不足'));
    }
    for (final used in [0, 89, 90, 91, 100, 101]) {
      expect(
        conditionKey(2, leap, used: used, limit: 100),
        used > 90 ? 'low' : null,
      );
      expect(spaceNotice(used, 100), contains(used > 90 ? '低于' : '无需'));
    }
  });
  test('账目缺失与零不同，只读本人本月，按发生日', () {
    final row = {'author': 'a', 'time': '2028-02-01', 'kind': '账目', 'cents': 0};
    String report(List<Map<String, dynamic>> rows) =>
        personalDraft(1, leap, 'a', rows);
    expect(
      report([
        {...row, 'author': 'b'},
        {...row, 'memberKey': 'other'},
        {...row, 'occurredAt': '2028-01-31'},
      ]),
      contains('未知'),
    );
    expect(report([row]), contains('¥0.00'));
    expect(
      report([
        {...row, 'cents': 123},
        {...row, 'cents': 456},
      ]),
      contains('¥5.79'),
    );
  });
}
