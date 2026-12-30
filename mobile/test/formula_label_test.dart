import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/formula_label.dart';

void main() {
  final fields = ['虚构甲', '东区', '虚构品', '版一', '阶段甲', '样罐背面', ''];
  test('任一字段修改后本人核对失效', () {
    final card = FormulaLabel(fields).confirm();
    for (var i = 0; i < 7; i++) {
      final changed = card.edit([...fields]..[i] = '变化');
      expect(changed.checked, isFalse);
    }
    expect(FormulaLabel.decode(card.encode()).checked, isTrue);
  });
  test('缺失和冲突只留草稿', () {
    for (var i = 0; i < 7; i++) {
      final draft = FormulaLabel([...fields]..[i] = i == 6 ? '两份标示不同' : '');
      expect(draft.confirm, throwsFormatException);
    }
  });
  test('地区和版本独立，同键不覆盖', () {
    final a = FormulaLabel(fields);
    final b = a.edit([...fields]..[1] = '西区');
    final c = a.edit([...fields]..[3] = '版二');
    expect(FormulaLabel.update([a, b], c, null), hasLength(3));
    expect(() => FormulaLabel.update([a, b], a, 1), throwsFormatException);
  });
}
