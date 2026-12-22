import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary.dart';

void main() {
  test('旧合影只接受本账号本家未删除的过去日记，历史名单不扩大范围', () {
    final row = <String, dynamic>{
      'author': 'a',
      'journalFamily': 'home',
      'kind': '时光日记',
      'time': '2020-02-02',
      'photo': 'fixture',
      'recipients': [
        {'family': 'home', 'member': 'old'},
      ],
    };
    expect(eligiblePhoto(row, 'a', 'home'), isTrue);
    expect(eligiblePhoto(row, 'b', 'home'), isFalse);
    expect(eligiblePhoto(row, 'a', 'other'), isFalse);
    for (final change in <Map<String, dynamic>>[
      {'trashedAt': '2021-01-01'},
      {'occurredAt': DateTime.now().toIso8601String()},
      {'time': 'unknown'},
      {'kind': '私人日记'},
      {'photo': null, 'video': 'fixture'},
      {
        'recipients': [
          {'family': 'other'},
        ],
      },
    ]) {
      expect(eligiblePhoto({...row, ...change}, 'a', 'home'), isFalse);
    }
  });
}
