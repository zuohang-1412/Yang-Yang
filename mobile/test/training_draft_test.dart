import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/training_draft.dart';
import 'package:yangyang/features/chat_service.dart';

void main() {
  const base = {
    '目标': '日常活动',
    '可用时间': '5 分钟',
    '器材': '无器材',
    '经验': '有基础',
    '排除项': '排除跳跃',
  };
  final request = TrainingRequest(base);
  const valid = '[300,[["原地踏步",80,30],["左右移步",80,30],["站姿伸展",80,0]]]';
  test('封闭选项，不接受额外资料', () {
    expect(() => TrainingRequest({...base, '备注': '感受'}), throwsFormatException);
    expect(
      () => TrainingRequest({...base, '目标': '个人记录'}),
      throwsFormatException,
    );
    expect(
      () => TrainingRequest({...base}..remove('经验')),
      throwsFormatException,
    );
  });
  test('所有选项组合均有符合整分钟和间歇的解', () {
    void visit(Map<String, String> current) {
      if (current.length < fields.length) {
        final key = fields.keys.elementAt(current.length);
        for (final value in fields[key]!) {
          visit({...current, key: value});
        }
        return;
      }
      final req = TrainingRequest(current);
      expect(sensitiveChat(req.prompt), false);
      final n = req.seconds ~/ 75;
      final rows = [
        for (int i = 0; i < n - 1; i++)
          [req.allowed[i % req.allowed.length], 60, 15],
        [req.allowed.first, 75, 0],
      ];
      expect(
        req.verify(jsonEncode([req.seconds, rows])),
        isNotNull,
        reason: req.prompt,
      );
    }

    visit({});
  });
  test('拒绝跳跃、器材、未知动作、额外文本和无法复核的时间', () {
    expect(request.verify(valid), contains('总时长 5 分钟'));
    for (final bad in [
      for (final name in ['哑铃弯举', '开合跳', '未知', '原地踏步加跳跃'])
        valid.replaceFirst('原地踏步', name),
      '$valid 另加一组',
      valid.replaceFirst('80,30', '80,30,"附注"'),
      valid.replaceFirst('300', '301'),
      valid.replaceFirst('80,30', '81,30'),
      valid.replaceFirst('80,30', '80,29'),
      valid.replaceFirst('80,0', '75,5'),
      valid.replaceFirst('80,30', '110,0'),
      valid.replaceFirst('80,30', '80.0,30'),
      valid.replaceAll('80', '90').replaceFirst('300', '330'),
      '[]',
      'null',
      '[300,{}]',
    ]) {
      expect(request.verify(bad), isNull, reason: bad);
    }
  });
  test('器材和经验分别控制动作范围', () {
    final jump = valid.replaceFirst('原地踏步', '开合跳');
    for (final level in fields['经验']!) {
      final req = TrainingRequest({...base, '经验': level, '排除项': '不排除跳跃'});
      expect(req.verify(jump), level == '入门' ? isNull : isNotNull);
    }
    final power = TrainingRequest({
      ...base,
      '目标': '力量练习',
      '经验': '入门',
      '器材': '有哑铃',
    });
    expect(power.verify(valid), isNull);
    expect(
      power.verify('[300,[["哑铃弯举",80,30],["徒手半蹲",80,30],["站姿提踵",80,0]]]'),
      isNotNull,
    );
  });
}
