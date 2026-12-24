import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/voice_notes.dart';

void main() {
  test('保留时间词且只允许整句', () {
    final rows = splitNotes('明天取快递，然后晚上洗衣服，明天取快递给孩子，晚上洗衣服后服药');
    expect(rows.where(adultTasks.contains), ['明天取快递', '晚上洗衣服']);
    expect(rows.length, 4);
  });
  test('完整短句独立勾选，拒绝混入敏感内容', () {
    final rows = splitNotes('买纸巾，然后取快递。孩子买纸巾、已用药，买纸巾，取快递123');
    expect(rows.where(adultTasks.contains), ['买纸巾', '取快递']);
    expect(rows.length, 5);
  });
  test('只接受对应数量的分类，模型不能新增或改写待办', () {
    expect(voiceLabels('["家务","采购"]', 2), ['家务', '采购']);
    for (final value in ['["家务"]', '["家务","已用药"]', '{}', '异常']) {
      expect(voiceLabels(value, 2), isNull);
    }
  });
}
