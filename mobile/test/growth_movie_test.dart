import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/growth_movie.dart';

void main() {
  test('导出前后复核，目录返回时撤权不写入', () async {
    final events = <String>[];
    await expectLater(
      saveMovie(
        choose: () async {
          events.add('choose');
          return true;
        },
        check: () async {
          events.add('check');
          if (events.contains('choose')) throw StateError('revoked');
        },
        write: () async {
          events.add('write');
        },
        finish: (ok) async {
          events.add('$ok');
        },
      ),
      throwsStateError,
    );
    expect(events, ['check', 'choose', 'check', 'false']);
  });
  test('落盘期间换号清除未确认副本', () async {
    bool valid = true;
    bool? kept;
    await expectLater(
      saveMovie(
        choose: () async => true,
        check: () async {
          if (!valid) throw StateError('session');
        },
        write: () async {
          valid = false;
        },
        finish: (ok) async {
          kept = ok;
        },
      ),
      throwsStateError,
    );
    expect(kept, false);
  });
}
