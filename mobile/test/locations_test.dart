import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/intake.dart';

void main() {
  testWidgets('R06 分布、盘亏、拆批补货与重试', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    await storeBasket('甲', ok, [
      StockEntry('a', '纸巾', '薄', '厅/柜', 1, 6, '包', '001234567890'),
    ]);
    Future<Map<String, dynamic>> read() async =>
        (await localInventory('甲', ok)).items.single;
    Future<void> move(
      String request,
      int revision,
      int n, {
      bool count = false,
    }) => placeStock(
      '甲',
      ok,
      item: 'a',
      request: request,
      revision: revision,
      from: count ? '' : '厅/柜',
      to: '卧室/架',
      quantity: n,
      labels: request == '1' ? 'X1 型号:软' : '\n',
    );
    await Future.wait([move('1', -6, 3), move('1', -6, 3)]);
    expect((await read())['places'], {'厅/柜': 3, '卧室/架': 3});
    await Future.wait([
      move('2', 1, 1),
      expectLater(move('3', 1, 1), throwsStateError),
    ]);
    expect((await read())['places'], {'厅/柜': 2, '卧室/架': 4});
    await expectLater(move('2', 1, 2), throwsStateError);
    expect((await localInventory('乙', ok)).items, isEmpty);
    expect((await read())['labels']['卧室/架'], 'X1 型号:软');
    await move('4', 2, 2);
    expect((await read())['location'], '卧室/架');
    for (var i = 0; i < 2; i++) {
      await localInventory(
        '甲',
        ok,
        use: (item: 'a', id: 'use', batch: null, quantity: 2, discard: false),
      );
      await localInventory(
        '甲',
        ok,
        batch: (
          item: 'a',
          id: 'batch',
          quantity: 3,
          bought: '2020-01-01',
          expires: '2030-01-01',
          cents: 5,
        ),
      );
      await localInventory(
        '甲',
        ok,
        use: (
          item: 'a',
          id: 'discard',
          batch: 'batch',
          quantity: 1,
          discard: true,
        ),
      );
    }
    expect((await read())['places'], {'卧室/架': 6});
    await stockReceipt(
      '甲',
      ok,
      'r',
      prepare: {
        'item': 'a',
        'intent': 's',
        'count': 3,
        'cost': 10,
        'bought': '2020-01-01',
        'expires': '2030-01-01',
        'bill': 'b',
      },
    );
    for (var i = 0; i < 2; i++) {
      await stockReceipt('甲', ok, 'r', apply: 's');
    }
    final row = await read();
    expect(row['places'], {'卧室/架': 9});
    expect(row['batches'], hasLength(3));
    await move('5', row['revision'], 1, count: true);
    final last = await read();
    expect(last['quantity'], 1);
    expect(last['places'], {'卧室/架': 1});
    expect([for (final b in last['batches']) b['remaining']], [0, 0, 1]);
    expect((await lookupStock('甲', ok, '001234567890'))?.location, '卧室/架');
    var calls = 0;
    await expectLater(
      placeStock(
        '甲',
        () async => ++calls == 1,
        item: 'a',
        request: 'lost',
        revision: last['revision'],
        from: '',
        to: '卧室/架',
        quantity: 0,
        labels: '',
      ),
      throwsStateError,
    );
    expect((await read())['quantity'], 1);
    await localInventory('甲', ok, mask: true);
    expect((await lookupStock('甲', ok, '001234567890'))?.location, '');
    expect((await read()).containsKey('places'), false);
    await expectLater(
      move('6', last['revision'], 2, count: true),
      throwsStateError,
    );
    await localInventory(
      '乙',
      ok,
      add: {
        'id': 'a',
        'name': '纸',
        'location': '厅',
        'quantity': 6,
        'unit': '包',
      },
    );
    Future<int> snapshot() async =>
        (await localInventory('乙', ok)).items.single['revision'];
    Future<void> stale(int version) => placeStock(
      '乙',
      ok,
      item: 'a',
      request: 'old',
      revision: version,
      from: '',
      to: '厅',
      quantity: 6,
      labels: '',
    );
    final initial = await snapshot();
    await localInventory(
      '乙',
      ok,
      use: (id: 'u', item: 'a', batch: null, quantity: 1, discard: false),
    );
    await expectLater(stale(initial), throwsStateError);
    final used = await snapshot();
    await localInventory(
      '乙',
      ok,
      batch: (
        item: 'a',
        id: 'b',
        quantity: 2,
        bought: '2020-01-01',
        expires: '2030-01-01',
        cents: 5,
      ),
    );
    await expectLater(stale(used), throwsStateError);
  });
}
