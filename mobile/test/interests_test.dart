import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/interests.dart';

void main() {
  test('四百万字符旧档补 ID 不超额，正文多一字符拒绝', () {
    final legacy = [
      {'kind': '原作', 'data': ''},
    ];
    legacy.single['data'] = 'a' * (4000000 - jsonEncode(legacy).length);
    final upgraded = identifyInterests(legacy);
    expect(jsonEncode(upgraded).length, greaterThan(4000000));
    expect(interestSize(upgraded), 4000000);
    upgraded.single['data'] += 'b';
    expect(interestSize(upgraded), greaterThan(4000000));
  });

  test('旧档补标识不占内容容量，移除后撤销仍用原标识', () {
    final old = [
      {'kind': '原作', 'text': '同名'},
      {'kind': '原作', 'text': '同名'},
    ];
    final before = identifyInterests(old);
    expect(before.first['id'], isNot(before.last['id']));
    expect(interestSize(before), jsonEncode(old).length);
    final after = identifyInterests([...before]..removeAt(0));
    expect(after.single['id'], before.last['id']);
    expect(identifyInterests(before), before);
  });

  test('课程仅接受完整 HTTPS 链接', () {
    expect(validCourse('https://example.org/art'), isTrue);
    for (final s in [
      'http://example.org',
      'file:///private',
      'https://me:pw@example.org',
      'https:abc',
    ]) {
      expect(validCourse(s), isFalse);
    }
  });
  test('拒绝空文件与伪装录音', () {
    expect(validRecording(Uint8List(0)), isFalse);
    expect(validRecording(Uint8List(100)), isFalse);
  });
}
