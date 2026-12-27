import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/reading_plan.dart';

void main() {
  test('课程跨日，前后相接可用，整晚占满无推荐', () {
    final board = ReadingBoard(
      revision: '',
      plans: [],
      books: [],
      lessons: [
        for (final h in [18, 19, 20, 23])
          ReadingLesson(title: '课', slot: '2099-01-01 $h:30'),
        const ReadingLesson(title: '课', slot: '2099-01-01 18:00'),
      ],
    );
    expect(readingFree(board, '2099-01-02 00:29'), false);
    expect(readingFree(board, '2099-01-02 00:30'), true);
    expect(readingFree(board, '2099-01-01 17:40'), true);
    expect(readingFree(board, '2099-01-01 17:41'), false);
    expect(readingFree(board, '2099-02-30 17:00'), false);
    expect(suggestions(board, '2099-01-01'), isEmpty);
  });
}
