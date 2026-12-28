import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/envelope.dart';

void main() {
  test('旧信首次核对获得独立编号，同文分开，冷启重核与撤回沿用原编号', () {
    Envelope old() => Envelope.decode(['文字', '春天', '2025-01-01', '同一收信人']);
    final one = old().confirm('同一收信人', '2025-01-02');
    final two = old().confirm('同一收信人', '2025-01-02');
    expect(one.id, hasLength(32));
    expect(one.id, isNot(two.id));
    final restored = Envelope.decode(one.toJson());
    expect(restored.confirm('同一收信人', '2025-01-02').id, one.id);
    expect(restored.withdraw().id, one.id);
    expect(restored.reschedule('2026-01-01').id, one.id);
  });
  test('到期只提醒，改期和撤回使原核对凭据失效', () {
    final draft = Envelope('文字', '春天', '2031-01-01');
    expect(draft.status('2030-12-31'), '草稿');
    expect(draft.status('2031-01-01'), '到期');
    final checked = draft.confirm('账号甲', '2031-01-01');
    expect(checked.matches('账号甲'), isTrue);
    expect(checked.matches('账号乙'), isFalse);
    expect(checked.reschedule('2032-01-01').matches('账号甲'), isFalse);
    expect(checked.withdraw().body, isEmpty);
    expect(checked.withdraw().status('2033-01-01'), '已撤回');
    expect(checked.withdraw().matches('账号甲'), isFalse);
    expect(() => draft.confirm('账号甲', '2030-12-31'), throwsStateError);
  });
}
