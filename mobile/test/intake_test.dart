import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/intake.dart';

void main() {
  test('包装换算和条码标识', () {
    expect(parsePack('抽纸十二提各六包'), ('抽纸', 12, 6, '包'));
    expect(parsePack('抽纸两提各六包。'), ('抽纸', 2, 6, '包'));
    expect(parsePack('抽纸半提各六包'), isNull);
    expect(parsePack('抽纸两提各六包'), ('抽纸', 2, 6, '包'));
    expect(codeKey('001234567890'), codeKey('0001234567890'));
    expect(codeKey('00123456'), '00123456');
  });
  testWidgets('整篮回滚、重放、换号与重复扫描', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    final a = StockEntry('a', '抽纸', '薄', '柜', 2, 6, '包', '001234567890');
    final b = StockEntry('b', '抽纸', '厚', '柜', 1, 3, '盒', '0001234567890');
    Future<void> save(List<StockEntry> rows) => storeBasket('甲', ok, rows);
    await expectLater(save([a, b]), throwsStateError);
    expect((await localInventory('甲', ok)).items, isEmpty);
    final rows = [a, b.approve()];
    await Future.wait([save(rows), save(rows)]);
    expect(
      (await localInventory('甲', ok)).items.map((e) => e['quantity']),
      unorderedEquals([12, 3]),
    );
    expect((await localInventory('乙', ok)).items, isEmpty);
    expect(await lookupStock('乙', ok, a.code), isNull);
    expect((await lookupStock('甲', ok, a.code))?.spec, '厚');
    await expectLater(
      save([StockEntry('a', '抽纸', '薄', '柜', 2, 9, '包', a.code)]),
      throwsStateError,
    );
    var calls = 0;
    await expectLater(
      storeBasket('甲', () async => ++calls == 1, [
        StockEntry('d', '纸', '大', '架', 1, 2, '张', ''),
      ]),
      throwsStateError,
    );
    expect((await localInventory('甲', ok)).items, hasLength(2));
    await expectLater(
      save([StockEntry('c', '纸', '薄', '柜', 1, 1, '卷', a.code)]),
      throwsStateError,
    );
  });
}
