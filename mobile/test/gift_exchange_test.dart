import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/ledger.dart';

void main() {
  test('婚礼同名隔离、重复关联、提醒、回礼丢回执与冷启', () {
    Posting cash(String id) =>
        Posting(id, '本', '卡', '支出', 100, 20201201, ['', '', '', ''], '');
    Posting gift(String id, String source, String person) => Posting(
      id,
      '本',
      '卡',
      '礼金关联',
      0,
      20201201,
      [person, '小林', '婚礼', '同学'],
      source,
    );
    final l = Ledger()
      ..post(cash('a'))
      ..post(cash('b'));
    l.post(gift('1', 'a', '甲'));
    l.post(gift('2', 'b', '乙'));
    expect(() => l.post(gift('3', 'a', '乙')), throwsStateError);
    expect(l.editable(cash('a')), isFalse);
    l.post(Posting('提醒', '本', '卡', '回礼提醒', 0, 20270101, [], 'a'));
    expect(l.balance('本', '卡'), -200);
    expect(l.budget('本', '卡', 202012), (200, 0));
    expect(l.budget('本', '卡', 202701), (0, 0));
    expect(l.find('本', '卡', null, 1, [], family: true), isEmpty);
    expect(l.report('本', '卡', 20201201, 20201231).csv, isNot(contains('同学')));
    for (final change in [0, 500]) {
      expect(
        () => l.preview('纠', '本', '卡', '甲', '测试', {'a': change}),
        throwsStateError,
      );
    }
    expect(
      () => l.post(Posting('未来', '本', '卡', '收到回礼', 150, 99991231, [], 'a')),
      throwsStateError,
    );
    final receipt = Posting('实收', '本', '卡', '收到回礼', 150, 20201230, [], 'a');
    l.post(receipt);
    final restored = Ledger(l.encode())..post(receipt);
    expect(restored.balance('本', '卡'), -50);
    expect(restored.gifts['b']!.fields.first, '乙');
    expect(restored.giftReminders, isEmpty);
    expect(restored.editable(receipt), isFalse);
    restored.post(
      Posting("旧凭据", "本", "卡", "收到回礼", 120, 99991231, [], "b"),
      recovering: true,
    );
    expect(Ledger(restored.encode()).balance("本", "卡"), 70);
  });
}
