import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/envelope.dart';

void main() {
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
