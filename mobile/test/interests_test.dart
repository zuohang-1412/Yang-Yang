import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/interests.dart';

void main() {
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
