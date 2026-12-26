import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  Future<bool> ok() async => true;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('yangyang/epoch'),
          (call) async => dir.path,
        );
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('同凭证去重、历史、终态与对象隔离', () async {
    Future<ClinicBook> save(
      String state, {
      String day = '2026-01-01',
      String source = '纸本',
    }) async => clinicBook(
      '甲',
      'self',
      ok,
      event: ClinicEvent('东城', '虚构门诊', '甲1', day, state, source),
      expected: (await clinicBook('甲', 'self', ok)).events.length,
    );
    await expectLater(save('预约', source: ''), throwsFormatException);
    await expectLater(save('预约', day: '2026-02-30'), throwsFormatException);
    await save('预约');
    await expectLater(save('预约'), throwsFormatException);
    await save('缺苗');
    await expectLater(save('改期'), throwsFormatException);
    await save('改期', day: '2026-01-02');
    expect((await save('到场', day: '2026-01-02')).events.length, 4);
    await expectLater(save('取消'), throwsFormatException);
    expect((await clinicBook('甲', 'child', ok)).events, isEmpty);
    await expectLater(
      clinicBook('甲', 'self', () async => false),
      throwsStateError,
    );
  });

  test('末次核权失效回滚，旧版不能改期，未收录地区可记', () async {
    final e = ClinicEvent('虚构区', '门诊', '甲', '2026-01-01', '预约', '纸本');
    int calls = 0;
    Future<bool> check() async => ++calls < 3;
    await expectLater(
      clinicBook('甲', 'self', check, event: e),
      throwsStateError,
    );
    calls = 0;
    await expectLater(
      clinicBook('甲', 'self', check, area: '东城', favorite: true),
      throwsStateError,
    );
    final data = await clinicBook('甲', 'self', ok, event: e);
    expect(data.stars, isEmpty);
    calls = 1;
    await expectLater(clinicBook('甲', 'self', check), throwsStateError);
    await expectLater(
      clinicBook(
        '甲',
        'self',
        ok,
        event: ClinicEvent('虚构区', '门诊', '甲', '2026-01-02', '改期', '电话'),
      ),
      throwsFormatException,
    );
  });
}
