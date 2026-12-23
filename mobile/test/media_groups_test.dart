import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/media_groups.dart';

void main() {
  MediaRef item(String id, String hash, {int? color, int size = 99}) =>
      MediaRef(
        id,
        id,
        size,
        hash,
        false,
        color == null ? null : Uint8List.fromList(List.filled(192, color)),
      );
  test('同大小不同摘要、大小不符、跨类型都不合组', () {
    expect(
      mediaGroups([
        item('a', 'x'),
        item('a', 'x'),
        item('b', 'y'),
        item('c', 'x', size: 98),
        item('d', 'x', color: 0),
      ]),
      isEmpty,
    );
  });
  test('相同视频保留全部引用，相似照片不混入重复组', () {
    final groups = mediaGroups([
      item('a', 'x'),
      item('b', 'x'),
      item('c', 'x'),
      item('d', 'p', color: 30),
      item('e', 'p', color: 30),
      item('f', 'q', color: 34),
      item('g', 'r', color: 39),
      item('h', 's', color: 210),
    ]);
    expect(groups.where((g) => !g.similar).map((g) => g.items.length), [3, 2]);
    expect(groups.singleWhere((g) => g.similar).items.map((e) => e.id), [
      'd',
      'f',
      'g',
    ]);
  });
  test('同内容按最近访问，未知和未来时间不推断，按大小降序', () {
    final now = DateTime.utc(2026, 12, 23);
    final old = now.subtract(const Duration(days: 90));
    final a = item('a', 'x'), b = item('b', 'x');
    final history = {usageKey('a', false, 'x'): old};
    ArchiveFile check() =>
        archiveFiles([a, a, b, item('c', 'y', size: 2)], history, now).first;
    expect(check().refs.length, 2);
    expect(check().last, isNull);
    final key = usageKey('b', false, 'x');
    history[key] = old;
    expect(check().idle(now), true);
    history[key] = now;
    expect(check().idle(now), false);
    history[key] = now.add(const Duration(days: 1));
    expect(check().last, isNull);
  });
}
