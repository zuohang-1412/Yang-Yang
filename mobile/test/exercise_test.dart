import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('训练只接收规范时段', () {
    const slot = '2026-12-30 08:00 至 2026-12-30 09:00';
    expect(trainingSlot(slot), slot);
    for (final bad in [
      '$slot 心率120',
      '路线 至 $slot',
      slot.replaceFirst('08', '10'),
      slot.replaceFirst('30', '32'),
      '\n$slot',
    ]) {
      expect(() => trainingSlot(bad), throwsFormatException);
    }
  });
  test('跨后台与暂停恢复不重复累加', () {
    final clock = ExerciseClock(0, 1000);
    expect(clock.elapsed(92000), 91000);
    final paused = clock.toggle(92000);
    expect(paused.elapsed(160000), 91000);
    expect(paused.toggle(160000).elapsed(161000), 92000);
    expect(clock.elapsed(0), 0);
  });
  testWidgets('训练快照重放、冲突、换号与失权', (t) async {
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

    final first = {'source': '课程甲', 'revision': 1, 'start': 1000};
    final next = {...first, 'revision': 2, 'start': null, 'saved': 10000};
    Future<Map<String, dynamic>> write(Map<String, dynamic> data) =>
        exercise('甲', '耐力', ok, next: data);
    await Future.wait([write(first), write(first)]);
    expect(await write(next), next);
    expect(await write(next), next);
    await expectLater(write({...next, 'saved': 0}), throwsStateError);
    await expectLater(write(first), throwsStateError);
    await expectLater(
      exercise('甲', '耐力', () async => false, next: first),
      throwsStateError,
    );
    expect(await exercise('甲', '耐力', ok), next);
    expect(await exercise('甲', '力量', ok), isEmpty);
    expect(await exercise('乙', '耐力', ok), isEmpty);
  });
}
