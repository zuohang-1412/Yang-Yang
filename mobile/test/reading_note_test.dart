import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
  test('摘记仅搜索本人标记的纯文字，不搜索附件、代记、同名日记和其他字段', () {
    const note = <String, dynamic>{
      'author': 'YY1',
      'subject': '自己',
      'readingNote': true,
      'body': '豆苗醒了',
      'title': '蓝色',
      'extra': '秘密',
    };
    bool matches(Map<String, dynamic> patch, String q) =>
        matchesReadingNote({...note, ...patch}, 'YY1', q);
    expect(matches({}, ' 豆苗 '), isTrue);
    expect(matches({}, '蓝色'), isTrue);
    expect(matches({}, '秘密'), isFalse);
    for (final patch in <Map<String, dynamic>>[
      {'readingNote': false},
      {'author': 'YY2'},
      {'subject': '豆豆'},
      {'memberKey': '家长'},
      {'journal': true},
      {'trashedAt': '昨日'},
      {'photo': '照片'},
      {'video': '视频'},
      {
        'recipients': ['YY2'],
      },
      {'kind': '日程'},
      {'body': ' '},
    ]) {
      expect(matches(patch, ''), isFalse, reason: patch.toString());
    }
  });
}
