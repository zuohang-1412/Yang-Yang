import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/exit_package.dart';

void main() {
  const owner = 'YY0000000001';
  test('清单区分可读原件、缺件、损坏与在线引用', () async {
    final pack = ExitPackage('family', owner);
    pack.add('a', '本人家庭素材', utf8.encode('{"title":"出游"}'));
    pack.add('b', '获准导出', null);
    pack.add(
      'c',
      '本人分享引用',
      utf8.encode('{"family":"a","record":"b","version":1}'),
    );
    final report = await inspectExit(pack.encode());
    expect(report.readable, 1);
    expect(report.issues.single, contains('缺件'));
    expect(report.references, 1);
    pack.files['records/1.json'] = [0];
    expect((await inspectExit(pack.encode())).issues.length, 2);
  });
  test('选批独立验包，其他资料超限不阻断，拒绝重复编号和额外文件', () async {
    final pack = ExitPackage('personal', owner, selected: {'ok'});
    pack.add('huge', '视频', null);
    pack.add('ok', '日记', utf8.encode('{"body":"私密"}'));
    expect(pack.rows.length, 1);
    expect((await inspectExit(pack.encode())).readable, 1);
    pack.files['extra'] = [1];
    await expectLater(inspectExit(pack.encode()), throwsFormatException);
    pack.files.remove('extra');
    pack.add('ok', '日记', utf8.encode('{"body":"私密"}'));
    await expectLater(inspectExit(pack.encode()), throwsFormatException);
  });
}
