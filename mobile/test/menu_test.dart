import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  test('换算后合并小数，重量容量和包装分开', () {
    expect(portions('米 0.0005 kg\n米 0.5 g\n米 0.2 L\n米 50 毫升\n米 1 包', 3), {
      '米 克': 3000,
      '米 毫升': 750000,
      '米 包': 3000,
    });
    for (final input in ['米 0 克', '米 -1 克', '米 0.0001 克', '米 1', '米 1e2 克']) {
      expect(() => portions(input, 1), throwsFormatException);
    }
  });
  test('重复保存和拆分不清任务，换料只更改本餐并留存已购', () {
    final w = MenuWeek({});
    void plan(String ingredient) =>
        w.plan('周一早餐', '粥', '在家', '虚构食谱', 1, ingredient, '洗米', '煮粥');
    plan('米 50 克');
    w.split();
    w.finish('周一早餐', '准备', true, 1);
    plan('米 50 克');
    w.split();
    expect(w.done('周一早餐', '准备'), isTrue);
    w.buy('米 克', '30', 'a');
    expect(() => w.buy('米 克', '25', 'a'), throwsStateError);
    expect(() => w.buy('米 克', '21', 'b'), throwsFormatException);
    plan('小米 50 克');
    expect(w.needs.containsKey('米 克'), isFalse);
    expect(w.bought('米 克'), '30');
    expect(w.remaining('米 克'), '0');
    expect(w.remaining('小米 克'), '50');
  });

  testWidgets('周菜单按周隔离与换料', (t) async {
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
    Future<MenuWeek> run([
      void Function(MenuWeek)? change,
      String owner = '甲',
      int week = 1,
    ]) => weeklyMenu(owner, week, ok, change);
    void first(MenuWeek w) =>
        w.plan('周一午餐', '汤', '家常', '虚构甲', 2, '豆腐 150 克\n豆腐 1 盒', '切块', '煮汤');
    await run(first);
    await run(
      (w) => w.plan('周二晚餐', '饭', '野餐', '虚构乙', 1, '豆腐 0.2 千克', '切块', '煮汤'),
    );
    await run((w) => w.split());
    await run((w) => w.finish('周二晚餐', '准备', true, 1));
    void buy(MenuWeek w) => w.buy('豆腐 克', '250', 'receipt');
    await run(buy);
    var w = await run(buy);
    expect(w.remaining('豆腐 克'), '250');
    expect(w.remaining('豆腐 盒'), '2');
    await run(
      (w) => w.plan('周一午餐', '汤', '家常', '虚构甲', 2, '白菜 150 克', '切块', '煮汤'),
    );
    w = await run();
    expect(w.remaining('豆腐 克'), '0');
    expect(w.remaining('白菜 克'), '300');
    expect(w.bought('豆腐 克'), '250');
    await run(first);
    w = await run((w) => w.split());
    expect(w.remaining('豆腐 克'), '250');
    expect(w.done('周二晚餐', '准备'), isTrue);
    await run((w) => w.plan('周二晚餐', '饭', '野餐', '虚构丙', 1, '米 1 杯', '淘米', '蒸饭'));
    await expectLater(
      run((w) => w.finish('周二晚餐', '准备', true, 1)),
      throwsStateError,
    );
    w = await run();
    expect(w.done('周二晚餐', '准备'), isFalse);
    expect((await run(null, '乙')).meals, isEmpty);
    expect((await run(null, '甲', 2)).meals, isEmpty);
    expect(portions('米 0.0005 千克\n米 0.5 克', 1)['米 克'], 1000);
    await expectLater(
      weeklyMenu('甲', 1, () async => false, first),
      throwsStateError,
    );
  });
}
