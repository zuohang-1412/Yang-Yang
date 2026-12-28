import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/oral_history.dart';

void main() {
  test('写完后授权过期，拒绝分享并清理临时包', () async {
    final root = await Directory.systemTemp.createTemp('oral-test-');
    addTearDown(() => root.delete(recursive: true));
    bool sent = false;
    await expectLater(
      sendOralPackage(root, Uint8List(64), () => false, (file) async {
        sent = true;
      }),
      throwsA(isA<TimeoutException>()),
    );
    expect(sent, isFalse);
    expect(root.listSync(), isEmpty);
  });
  test('目标拒收也不留下文件', () async {
    final root = await Directory.systemTemp.createTemp('oral-test-');
    addTearDown(() => root.delete(recursive: true));
    await expectLater(
      sendOralPackage(root, Uint8List(64), () => true, (file) async {
        throw StateError('cancel');
      }),
      throwsStateError,
    );
    expect(root.listSync(), isEmpty);
  });
}
