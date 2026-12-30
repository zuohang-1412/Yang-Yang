import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('跨时区重读春季缺口和秋季重复分钟仍按原钟面', () {
    expect(
      restDays([
        ['本人', '2025-03-09 02:30', '2025-03-09 03:30'],
        ['本人', '2025-11-02 01:30', '2025-11-02 02:30'],
      ]),
      {'2025-03-09': 60, '2025-11-02': 60},
    );
  });
  testWidgets('同值分笔、重试冲突与隔离', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    final alarms = <String, int>{};

    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipChannel, (
      call,
    ) async {
      if (call.method == 'authorized') return true;
      if (call.method == 'cardReminders') return alarms;
      if (call.method == 'setCard') {
        alarms[call.arguments['id']] = call.arguments['dueMs'];
        return true;
      }
      return null;
    });
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    final data = ['本人', '2025-01-01 08:00', '120', '斤', '秤'];
    Future<List<List<String>>> save(String id) =>
        bodyRest('甲', ok, id: id, values: data);
    await Future.wait([save('a'), save('a')]);
    expect((await save('b')).length, 2);
    data[2] = '130';
    await expectLater(save('a'), throwsStateError);
    await save('c');
    data[1] = '2025-01-01 07:59';
    data[2] = '119';
    expect((await save('d')).map((r) => r[2]), ['119', '120', '120', '130']);
    expect(await bodyRest('乙', ok), isEmpty);
    await expectLater(bodyRest('甲', () async => false), throwsStateError);
  });
  test('跨夜与多段小憩取并集', () {
    expect(
      restDays([
        for (final pair in [
          ('01 23:00', '02 06:00'),
          ('02 12:00', '02 12:30'),
          ('02 12:15', '02 13:00'),
          ('02 12:20', '02 12:25'),
        ])
          ['本人', '2025-01-${pair.$1}', '2025-01-${pair.$2}'],
      ]),
      {'2025-01-01': 60, '2025-01-02': 420},
    );
  });
  test('原单位换算与空闲白名单', () {
    expect(convertWeight('120', '斤', '千克'), 60);
    expect(convertWeight('1', '磅', '千克'), closeTo(.45359237, 1e-9));
    for (final v in [
      '2025-02-29 10:00',
      '2025-02-01 24:00',
      '2025-02-01 10:00 秤',
    ]) {
      expect(() => freeSlot(v, '2025-03-01 12:00'), throwsFormatException);
    }
    expect(
      () => freeSlot('2025-01-01 11:00', '2025-01-01 10:00'),
      throwsFormatException,
    );
  });
}
