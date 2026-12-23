import 'package:yangyang/features/inventory_batch.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/inventory.dart';

void main() {
  test('按分解析价格，校验自然日和先后顺序', () {
    expect(unitCents('0'), 0);
    expect(unitCents('3.5'), 350);
    expect(unitCents('99999999.99'), 9999999999);
    for (final v in ['-1', '1.234', '1e2', 'NaN', '100000000', '']) {
      expect(unitCents(v), isNull);
    }
    final now = DateTime(2024, 2, 29);
    expect(validPurchase('2024-02-29', '2024-02-29', now), isTrue);
    for (final d in ['2023-02-29', '2024-02-30', '2024-03-01', '2024-2-1']) {
      expect(validPurchase(d, '2025-01-01', now), isFalse);
    }
    expect(validPurchase('2024-02-29', '2024-02-28', now), isFalse);
  });
  test('按名称或位置匹配，数量仅接受正整数', () {
    final r = {'name': '纸巾', 'location': '玄关柜第二层', 'unit': '包'};
    expect(matchesItem(r, ' 纸 '), isTrue);
    expect(matchesItem(r, '第二层'), isTrue);
    expect(matchesItem(r, '包'), isFalse);
    for (final input in ['0', '-1', '1.5', '100000000', '']) {
      expect(itemQuantity(input), isNull);
    }
    expect(itemQuantity('6'), 6);
  });
  testWidgets('失权回滚、重试去重、同名异地、遮挡不读取图片和换号隔离', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    final row = {
      'id': 'one',
      'name': '纸巾',
      'location': '玄关柜第二层',
      'quantity': 6,
      'unit': '包',
      'photo': Uint8List.fromList([0, 1]),
    };
    int calls = 0;
    await expectLater(
      localInventory('甲', () async => ++calls == 1, add: row),
      throwsStateError,
    );
    expect((await localInventory('甲', ok)).items, isEmpty);
    await Future.wait([
      for (int i = 0; i < 2; i++) localInventory('甲', ok, add: row),
    ]);
    final result = await localInventory(
      '甲',
      ok,
      add: {...row, 'id': 'two', 'location': '卧室', 'photo': null},
    );
    expect(result.items, hasLength(2));
    expect(result.items.first['location'], '卧室');
    await localInventory('甲', ok, mask: true);
    final masked = await localInventory('甲', ok);
    expect(masked.hidden, isTrue);
    expect(masked.items.last.containsKey('photo'), isFalse);
    expect((await localInventory('乙', ok, mask: false)).items, isEmpty);
    expect((await localInventory('甲', ok, mask: false)).items.last['photo'], [
      0,
      1,
    ]);
    StockBatch make(String id, [int quantity = 1]) => (
      id: id,
      item: 'one',
      quantity: quantity,
      bought: '2024-02-29',
      cents: 350,
      expires: '2024-03-02',
    );
    Future<void> submit(String id, [int quantity = 1]) async {
      await localInventory('甲', ok, batch: make(id, quantity));
    }

    calls = 0;
    await expectLater(
      localInventory('甲', () async => ++calls == 1, batch: make('lost')),
      throwsStateError,
    );
    await expectLater(
      localInventory('乙', ok, batch: make('lost')),
      throwsStateError,
    );
    await Future.wait([submit('a'), submit('a'), submit('b'), submit('c', 2)]);
    await expectLater(submit('a', 2), throwsStateError);
    final saved = (await localInventory('甲', ok)).items;
    expect(saved.last['quantity'], 10);
    expect(saved.last['batches'], hasLength(3));
    expect(saved.first['batches'], isEmpty);
    await submit('max', 99999989);
    await expectLater(submit('overflow'), throwsStateError);
    expect((await localInventory('甲', ok)).items.last['quantity'], 99999999);
    await Future.wait([
      for (int i = 0; i < 2; i++)
        localInventory('丙', ok, add: row, batch: make('one', 6)),
    ]);
    final initial = (await localInventory('丙', ok)).items.single;
    expect(initial['quantity'], 6);
    expect(initial['batches'], hasLength(1));
  });
}
