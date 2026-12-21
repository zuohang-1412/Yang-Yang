import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('待办仅接受单行有效标题，按用户可见字符计数', () {
    for (final s in ['', ' 　', '\u200b', '甲\n乙', '海' * 121]) {
      expect(todoTitle(s), isNull);
    }
    expect(todoTitle(' 周末去看海 '), '周末去看海');
    expect(todoTitle('🌊' * 120), '🌊' * 120);
  });
}
