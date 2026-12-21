import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/family_space.dart';

void main() {
  test('甲乙甲和迟到结果', () async {
    final visits = FamilyVisits();
    final a = visits.advance();
    final pending = Future(() => visits.accepts(a));
    final b = visits.advance();
    final again = visits.advance();
    expect(await pending, isFalse);
    expect(visits.accepts(b), isFalse);
    expect(visits.accepts(again), isTrue);
  });
  test('换号、换家、退出重加和草稿', () {
    expect({
      for (final id in ['a', 'b'])
        for (final h in ['1', '2'])
          for (final m in ['x', 'y']) attachmentPath('/local', id, h, m),
    }, hasLength(8));
    expect(inFamily({'memberKey': 'member:12:p', 'draft': '甲'}, '1'), isFalse);
    expect(
      inFamily({
        'recipients': [
          {'family': '12'},
        ],
      }, '1'),
      isFalse,
    );
    expect(inFamily({'body': '私人'}, '1'), isTrue);
  });
}
