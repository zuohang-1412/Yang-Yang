import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/originals.dart';

void main() {
  test('清单绑定本人、记录、版本和视频字节，不能用预览或旧包替代', () {
    final row = {
      'author': 'a',
      'id': 'one',
      'body': '虚构',
      'video': 'a' * 64,
      'videoBytes': 100,
      'version': 1,
    };
    final code = videoCode('a', row);
    expect(missingVideos('a', code, {}), [code]);
    expect(missingVideos('a', code, {code}), isEmpty);
    for (final field in [
      {'video': 'b' * 64},
      {'id': 'two'},
      {'version': 2},
      {'videoBytes': 101},
    ]) {
      expect(
        missingVideos('a', code, {
          videoCode('a', {...row, ...field}),
        }),
        [code],
      );
    }
    expect(() => missingVideos('b', code, {}), throwsFormatException);
    expect(
      () => missingVideos('a', code.substring(1), {}),
      throwsFormatException,
    );
    expect(missingVideos('a', '$code\n$code', {}), [code]);
  });
}
