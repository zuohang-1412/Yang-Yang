import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/goal.dart';
import 'package:yangyang/features/growth_recap.dart';

void main() {
  test('旧目标同名也独立，编辑、完成和重读保留标识', () {
    const old = Goal('春天', '生活', '一天', '进行中');
    final a = old.identified(), b = old.identified();
    expect(a.id, isNot(b.id));
    expect(
      Goal.fromJson(a.edit('春天', '练习', '三天').withStatus('完成').toJson()).id,
      a.id,
    );
  });
  test('分享只投影已选作品，目标不影响载荷', () {
    const art = StageItem('w', '原作', '春天', true);
    const goal = StageItem('g', '练习', '秘密', false);
    final days = {'w': '2025-05-01', 'g': '2023-04-01'};
    expect(timeline([art, goal], days).first, goal);
    expect(workCopy([art, goal], days), workCopy([art], days));
    expect(workCopy([goal], days), '');
    expect(recommend([art, goal], {'练习'}), [art]);
  });
}
