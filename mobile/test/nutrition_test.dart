import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  testWidgets('饮食确认去重、草稿取消和换号隔离', (t) async {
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
    final food = ['米饭', '120', '200', '谷类', '虚构标签', '130', '估算'];
    Future<List<List<String>>> save(List<String> values) =>
        nutrition('甲', ok, id: 'a', values: values);
    await Future.wait([save(food), save(food)]);
    final rows = await nutrition('甲', ok);
    expect(rows.single.take(7), food);
    final draft = List.of(rows.single.take(7))..[1] = '222';
    await expectLater(save(draft), throwsStateError);
    expect((await nutrition('甲', ok)).single[1], '120');
    expect(await nutrition('乙', ok), isEmpty);
    await expectLater(nutrition('甲', () async => false), throwsStateError);
    for (final bad in ['0', '-2', 'NaN', '1e5']) {
      await expectLater(save([...food]..[1] = bad), throwsFormatException);
    }
  });
}
