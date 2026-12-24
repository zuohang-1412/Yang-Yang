import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/shopping.dart';

void main() {
  test('行号唯一且完整，模型不能替换原行或附加金额', () {
    final rows = shoppingRows('纸巾 本人 2 12.50\n纸巾 伴侣 3 18')!;
    expect(rows.last.count, 3);
    expect(rows.first.title, '采购 · 纸巾 本人 2 12.50');
    expect(categories('[[2,"其他"],[1,"日用"]]', 2), ['日用', '其他']);
    for (final value in [
      '[[1,"日用"]]',
      '[[1,"日用"],[1,"其他"]]',
      '[[0,"日用"],[2,"其他"]]',
      '[[3,"日用"],[2,"其他"]]',
      '[[1,"日用",99],[2,"其他"]]',
      '[[1,"12元"],[2,"其他"]]',
      '错误',
    ]) {
      expect(categories(value, 2), isNull);
    }
  });
  test('外发限成人普通商品，手动支持其他品名', () {
    final mixed = shoppingRows('洗衣粉 2 袋\n橄榄油1瓶\n纸巾\n血压药 本人 1 20')!;
    expect(mixed.map((r) => r.allowed), [true, true, true, false]);
    expect(mixed.map((r) => r.count), [2, 1, null, 1]);
    expect(shoppingRows('血压药 本人 1 20')!.single.allowed, false);
    expect(shoppingRows('咖啡 孩子 1 20'), isNull);
    expect(shoppingRows('咖啡 本人 0 20'), isNull);
  });
}
