import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/object_book.dart';

void main() {
  test('听过、自己说与改名编辑分开，重试不覆盖原署名', () {
    final b = ObjectBook([]);
    void save(String op, String kind, String text, [String by = '小青']) =>
        b.apply({
          'op': op,
          'id': 'a',
          'kind': kind,
          'text': text,
          'date': '2024-02-29',
        }, by);
    save('1', 'card', '杯子');
    save('2', 'heard', '');
    expect(b.rows.single['events'], hasLength(1));
    save('3', 'said', ' 杯杯 ');
    save('3', 'said', ' 杯杯 ', '新名');
    save('4', 'edit', '茶杯', '新名');
    final row = b.rows.single;
    expect(row['author'], '小青');
    expect(row['events'], hasLength(2));
    expect(row['events'].last['text'], ' 杯杯 ');
    expect(row['events'].last['author'], '小青');
    expect(() => save('5', 'said', ' '), throwsFormatException);
    expect(row['events'].last['object'], '杯子');
    for (final date in [
      '0000-01-01',
      '-0001-01-01',
      '2025-02-29',
      '9999-01-01',
    ]) {
      expect(ObjectBook.validDate(date), isFalse);
      b.apply({'kind': 'said', 'id': 'a', 'op': '3', 'date': date}, '新名');
    }
    b.apply({'kind': 'remove', 'id': 'a', 'event': '2'}, '新名');
    expect(row['events'], hasLength(1));
    b.apply({'kind': 'delete', 'id': 'a'}, '新名');
    save('6', 'delete', '');
    expect(b.rows, isEmpty);
  });
}
