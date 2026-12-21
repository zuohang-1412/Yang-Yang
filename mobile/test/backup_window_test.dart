import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/backup_window.dart';

void main() {
  test('版本独立计时，恢复重验当前权限及清除标记', () {
    final start = DateTime.utc(2030);
    var now = start;
    var allowed = true, deleted = false;
    final window = BackupWindow(
      () => now,
      (owner, _) => owner == '甲' && allowed,
      (_, id) => deleted && id == '日记',
    );
    final first = (owner: '甲', record: '日记', captured: start);
    window.importVerified(first, '一');
    now = start.add(const Duration(days: 8));
    final second = (owner: '甲', record: '日记', captured: now);
    window.importVerified(second, '二');
    expect(window.list('甲'), [second, first]);
    expect(window.list('乙'), isEmpty);
    allowed = false;
    expect(window.recover(second), isNull);
    allowed = true;
    now = start.add(const Duration(days: 30));
    expect(window.recover(first), isNull);
    expect(window.recover(second), '二');
    deleted = true;
    window.importVerified(second, '回放');
    expect(window.recover(second), isNull);
    expect(window.list('甲'), isEmpty);
  });
}
