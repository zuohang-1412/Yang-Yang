import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/playlist.dart';
import 'package:yangyang/features/child_mode.dart';

void main() {
  test('选播绑定版本和来源，笔记和进度不参与，取消与年龄调整立即生效', () {
    final story = Track('故事', '中', 3, null, audio: 'AA==');
    final course = Track('课程', '中', 5, 'https://example.invalid/a');
    final list = [story, course];
    final ids = {childTrackId(story), childTrackId(course)};
    story.note = '私人';
    story.second = 6;
    expect(childQueue(list, 3, ids), [story]);
    expect(childQueue(list, 6, ids), list);
    ids.remove(childTrackId(story));
    course.link = 'https://example.invalid/b';
    expect(childQueue(list, 6, ids), isEmpty);
  });
}
