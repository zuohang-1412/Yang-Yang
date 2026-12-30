import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/shortlist.dart';

void main() {
  Offer sample({
    String qty = '3',
    String price = '10',
    String size = 'M',
    String url = 'https://shop.invalid/a',
  }) => Offer.parse(['商品链接', url, '袜子', 'A', size, qty, price, '9']);
  test('按分存储，单价四舍五入，极低价保留提示', () {
    expect(sample().unit, '3.33');
    expect(sample(qty: '2', price: '0.01').unit, '0.01');
    expect(sample(price: '0.01').unit, '<0.01');
    for (final bad in ['0', '-1', '1e3', '2.0', '10000']) {
      expect(() => sample(qty: bad), throwsFormatException);
    }
    for (final bad in ['0', '1.001', '1e2', '-1']) {
      expect(() => sample(price: bad), throwsFormatException);
    }
  });
  test('降价只在整包价从上方到达目标时触发', () {
    final a = sample();
    final b = a.quote('9');
    expect(b.alert, isTrue);
    expect(b.quote('9').alert, isFalse);
    expect(b.quote('8').alert, isFalse);
    expect(b.quote('10').quote('8').alert, isTrue);
    expect(Offer.restore(b.data).spec, a.spec);
  });
  test('共享只接受规范五字段，夹带来源、备注、错误类型或越界均拒收', () {
    final a = sample();
    expect(readOffer(a.payload), a.summary);
    for (final bad in [
      '["袜子","A","M",3,1000,"手记"]',
      '{"note":"秘密"}',
      '["袜子","A","M",0,1000]',
      '["袜子","A","M",3,1000.0]',
      '["袜子","A","M",3,-1]',
      '["https://example.invalid","A","M",3,1000]',
    ]) {
      expect(() => readOffer(bad), throwsFormatException);
    }
  });
  test('丢回执重读保留单条达标记录，确认后相同报价不再提醒', () {
    final recovered = Offer.restore(sample().quote('9').data);
    expect(recovered.pending, 900);
    expect(recovered.quote('9').pending, 900);
    expect(recovered.mark(ack: true).quote('9').pending, isNull);
  });
  test('规格与包装隔离，共享排除来源和目标', () {
    expect(sample().spec, isNot(sample(size: 'L').spec));
    expect(sample().spec, isNot(sample(qty: '4').spec));
    expect(sample().summary, isNot(contains('invalid')));
    for (final bad in [
      'javascript:x',
      'https://',
      'https://user@shop.invalid',
    ]) {
      expect(() => sample(url: bad), throwsFormatException);
    }
  });
}
