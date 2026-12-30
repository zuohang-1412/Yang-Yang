import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('同品比对忽略顺序和重复，异品隔离', () {
    final a = {'product': '甲', 'version': 'A', 'label': '水，油、油'};
    final b = {'product': '甲', 'version': 'B', 'label': '盐, 水'};
    expect(careDiff(a, b), '新增 盐 · 移除 油');
    expect(careDiff(a, {...b, 'product': '乙'}), isNull);
    expect(careDiff(a, a), isNull);
  });
  test('代买严格白名单，拒收附加字段、路径及越界数量', () {
    const good = '[["甲","A",1],["甲","v1.2",2]]';
    expect(careOrder([('甲', 'A', 1), ('甲', 'v1.2', 2)]), good);
    expect(readCareOrder(good), '甲 · A × 1\n甲 · v1.2 × 2');
    for (final bad in [
      '[["甲","A",1,"私密"]]',
      '[["/tmp/a.png","A",1]]',
      '[["甲","A",0]]',
      '[["甲","A",1.0]]',
      '[["甲","A",1],["甲","A",2]]',
      '[["甲","A",1],["乙","B",2,{"photo":"私密"}]]',
      '{}',
    ]) {
      expect(() => readCareOrder(bad), throwsFormatException);
    }
  });
  testWidgets('护理快照重放、冲突、换号与失权', (t) async {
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
        careJournal('甲', '耐力', ok, next: data);
    await Future.wait([write(first), write(first)]);
    expect(await write(next), next);
    expect(await write(next), next);
    await expectLater(write({...next, 'saved': 0}), throwsStateError);
    await expectLater(write(first), throwsStateError);
    await expectLater(
      careJournal('甲', '耐力', () async => false, next: first),
      throwsStateError,
    );
    expect(await careJournal('甲', '耐力', ok), next);
    expect(await careJournal('甲', '力量', ok), isEmpty);
    expect(await careJournal('乙', '耐力', ok), isEmpty);
  });
}
