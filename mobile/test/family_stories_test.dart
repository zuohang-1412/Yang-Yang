import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/family_stories.dart';

void main() {
  test('国内零点切换童言发生日', () {
    expect(storyToday(DateTime.utc(2026, 12, 25, 15, 59, 59)), '2026-12-25');
    expect(storyToday(DateTime.utc(2026, 12, 25, 16)), '2026-12-26');
  });
}
