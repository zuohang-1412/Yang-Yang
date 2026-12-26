import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/media_redaction.dart';

import 'dart:ui';

void main() {
  test('反向框选向外取整，边界不漏像素', () {
    final box = maskArea(
      const Offset(301, 150),
      const Offset(-3, 1),
      const Size(300, 150),
    )!;
    expect([box.left, box.top, box.right, box.bottom], [0, 66, 10000, 10000]);
    expect(maskArea(Offset.zero, Offset.zero, const Size(200, 200)), isNull);
  });
}
