import 'package:yangyang/api/client.g.dart' show AssignedTodo, TodoBoard;
import 'package:yangyang/features/todo.dart' show purchaseDiffers;
import 'package:yangyang/features/inventory_batch.dart';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';
import 'package:yangyang/features/inventory.dart';

void main() {
  testWidgets('只扣选中批次，未关联和护理不扣，拒绝超限图及护理扣片', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'one',
        'name': '纸尿裤',
        'location': '柜',
        'quantity': 1,
        'unit': '片',
      },
    );
    await localInventory(
      '甲',
      ok,
      batch: (
        id: 'first',
        item: 'one',
        quantity: 1,
        bought: '2024-02-29',
        cents: 350,
        expires: '2027-03-02',
      ),
    );
    Future<void> record(
      String id,
      String kind, {
      bool link = false,
      Uint8List? photo,
    }) async {
      await localCare(
        '甲',
        '家/娃/权',
        ok,
        entry: (
          id: id,
          kind: kind,
          name: '',
          time: 1,
          item: link ? 'one' : null,
          batch: link ? 'first' : null,
          photo: photo,
        ),
      );
    }

    await record('1', '干');
    await record('2', '便便', link: true);
    await record('2', '便便', link: true);
    await record('3', '洗澡');
    await expectLater(record('4', '湿', link: true), throwsStateError);
    await expectLater(record('5', '抚触', link: true), throwsArgumentError);
    await expectLater(
      record('6', '湿', photo: Uint8List(524289)),
      throwsArgumentError,
    );
    final item = (await localInventory('甲', ok)).items.single;
    expect(item['quantity'], 1);
    expect(item['batches'].single['remaining'], 0);
    expect(item['uses'], hasLength(1));
    expect(await localCare('甲', '家/娃/权', ok), hasLength(3));
  });
  testWidgets('混合一次，最后一片并发、丢回执重试、跨家换号及撤权回滚', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'one',
        'name': '纸尿裤',
        'location': '柜',
        'quantity': 1,
        'unit': '片',
      },
    );
    CareEntry change(String id, [int value = 1]) => (
      id: id,
      kind: '混合',
      name: '',
      time: 123,
      item: 'one',
      batch: null,
      photo: Uint8List.fromList([value]),
    );
    Future<List<Map<String, dynamic>>> read([
      String target = '家/娃/权',
      String owner = '甲',
    ]) => localCare(owner, target, ok);
    Future<void> save(String id) async {
      await localCare('甲', '家/娃/权', ok, entry: change(id));
    }

    var n = 0;
    await expectLater(
      localCare('甲', '家/娃/权', () async => ++n == 1, entry: change('lost')),
      throwsStateError,
    );
    expect(await read(), isEmpty);
    final results = await Future.wait([
      for (final id in ['a', 'b']) save(id).then((_) => id, onError: (_) => ''),
    ]);
    final id = results.where((s) => s.isNotEmpty).single;
    await save(id);
    await expectLater(
      localCare('甲', '家/娃/权', ok, entry: change(id, 2)),
      throwsStateError,
    );
    expect((await read()).single.containsKey('photo'), isFalse);
    expect(await carePhoto('甲', '家/娃/权', id, ok), [1]);
    await expectLater(carePhoto('甲', '家/娃/新权', id, ok), throwsStateError);
    await expectLater(
      carePhoto('甲', '家/娃/权', id, () async => false),
      throwsStateError,
    );
    expect((await read()).single['kind'], '混合');
    expect((await localInventory('甲', ok)).items.single['quantity'], 0);
    await expectLater(save('c'), throwsStateError);
    for (final key in ['家/娃/新权', '家/弟/权', '另家/娃/权']) {
      expect(await read(key), isEmpty);
    }
    expect(await read('家/娃/权', '乙'), isEmpty);
    await expectLater(
      localCare('甲', '家/娃/权', () async => false),
      throwsStateError,
    );
  });
  testWidgets('同一建议只生成一张本人单，核对旧余量、撤权和发送竞争', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'one',
        'name': '米',
        'location': '私人柜',
        'quantity': 1,
        'unit': '袋',
      },
    );
    final data = await localInventory(
      '甲',
      ok,
      reminder: (item: 'one', floor: 4),
    );
    final id = data.items.single['proposal'] as String;
    Future<void> create(int quantity, Future<bool> Function() verify) async {
      await localInventory(
        '甲',
        verify,
        draft: (
          proposal: id,
          floor: 4,
          quantity: quantity,
          count: 5,
          batches: '[]',
        ),
      );
    }

    var checks = 0;
    await expectLater(create(1, () async => ++checks == 1), throwsStateError);
    await expectLater(create(0, ok), throwsStateError);
    expect(await todoRows('甲'), isEmpty);
    final results = await Future.wait([
      for (var i = 0; i < 2; i++)
        create(1, ok).then((_) => true, onError: (_) => false),
    ]);
    expect(results.where((v) => v), hasLength(1));
    final row = (await todoRows('甲')).single;
    expect(row.title, '采购 · 米 × 5 袋');
    expect(await todoRows('乙'), isEmpty);
    await transitionRestock('甲', row, ok, recipient: 'member');
    await expectLater(
      transitionRestock('甲', row, ok, completed: 1),
      throwsStateError,
    );
    await rejectFirstHandoff('甲', row, 'member', ok);
    expect((await todoRows('甲')).single.state, row.state);
    await transitionRestock('甲', row, ok, recipient: 'member');
    final pending = (await todoRows('甲')).single;
    await expectLater(
      rejectFirstHandoff('甲', pending, 'member', ok),
      throwsStateError,
    );
    await expectLater(
      transitionRestock('甲', pending, ok, recipient: 'other'),
      throwsStateError,
    );
    await transitionRestock('甲', pending, ok, withdrawn: true);
    final restored = (await todoRows('甲')).single;
    expect(restored.id, isNot(id));
    await expectLater(create(1, ok), throwsStateError);
    await transitionRestock('甲', restored, ok, completed: 1);
    expect((await localInventory('甲', ok)).items.single['quantity'], 1);
  });

  test('按本人发出的建议编号匹配，忽略同名及收到的单，失去同步时隐藏旧状态', () {
    final row = <String, dynamic>{
      'name': '米',
      'location': '厨房',
      'unit': '袋',
      'quantity': 0,
      'minimum': 2,
      'proposal': 'ours',
      'batches': [],
    };
    AssignedTodo order(String id, {bool incoming = false}) => AssignedTodo(
      revision: 1,
      requestId: 'test',
      rotated: false,
      hasNext: false,
      history: const [],
      senderOperation: '',
      recipientOperation: '',
      senderMs: 0,
      recipientMs: 0,
      dueMs: 0,
      todo: id,
      title: '采购 · 米 × 2 袋',
      incoming: incoming,
      name: '虚构采购人',
      accepted: true,
    );
    String? summary(List<AssignedTodo> items) => restockLine(
      row,
      TodoBoard(deleted: const [], people: const [], items: items),
    );
    expect(
      summary([order('other'), order('ours', incoming: true)]),
      contains('未查到关联采购单'),
    );
    final line = summary([order('ours'), order('ours')])!;
    expect('已有采购单'.allMatches(line), hasLength(1));
    expect(line, isNot(contains('虚构采购人')));
    expect(restockLine(row, null), contains('暂无法核实'));
  });
  test('本人下限严格不足，零库存、旧库存和缺值分别核对', () {
    final r = <String, dynamic>{
      'name': '米',
      'location': '柜',
      'unit': '袋',
      'quantity': 0,
      'batches': <Map<String, dynamic>>[],
    };
    expect(restockLine(r, null), isNull);
    r['minimum'] = 0;
    expect(restockLine(r, null), isNull);
    r['minimum'] = 2;
    expect(restockLine(r, null), contains('余量 0 袋'));
    r['quantity'] = 2;
    expect(restockLine(r, null), isNull);
    r['quantity'] = 1;
    expect(restockLine(r, null), contains('未分批 1 袋'));
    r['quantity'] = null;
    expect(restockLine(r, null), contains('请本人核对'));
    r['quantity'] = 1;
    r['batches'] = [
      {'remaining': null},
    ];
    expect(restockLine(r, null), contains('请本人核对'));
    r['minimum'] = null;
    expect(restockLine(r, null), contains('请本人核对'));
  });
  test('耐用品按分四舍五入，零次和未知不推断', () {
    expect(
      costSummary(60000, 6000, 26000, 40),
      contains('净投入 ¥400.00 · 次均 ¥10.00'),
    );
    expect(costSummary(1, 0, 0, 2), contains('次均 ¥0.01'));
    expect(costSummary(0, 0, 1, 2), contains('次均 -¥0.01'));
    expect(costSummary(0, 0, 0, 0), contains('暂无次均'));
    expect(costSummary(null, 6000, 0, 40), contains('成本未知'));
  });
  testWidgets('收货事务失权回滚，重试一次入库，退货独立扣批次且不改订单', (t) async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    FlutterSecureStorage.setMockInitialValues({});
    Future<bool> ok() async => true;
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'one',
        'name': '洗衣液',
        'location': '阳台',
        'quantity': 1,
        'unit': '瓶',
        'photo': null,
      },
    );
    final data = {
      'intent': 'batch',
      'bill': 'ref',
      'item': 'one',
      'bought': '2025-01-01',
      'expires': '2035-01-01',
      'count': 2,
      'cost': 3601,
    };
    await stockReceipt('甲', ok, 'r', prepare: data);
    expect(await stockReceipt('乙', ok, 'r'), isNull);
    expect(await stockReceipt('甲', ok, 'r'), data);
    var calls = 0;
    await expectLater(
      stockReceipt('甲', () async => ++calls == 1, 'r', apply: 'batch'),
      throwsStateError,
    );
    expect((await localInventory('甲', ok)).items.single['quantity'], 1);
    await Future.wait([
      for (var i = 0; i < 4; i++) stockReceipt('甲', ok, 'r', apply: 'batch'),
    ]);
    final stock = (await localInventory('甲', ok)).items.single;
    expect(stock['quantity'], 3);
    expect((stock['batches'] as List).map((b) => b['cents']), [1800, 1801]);
    const cost = (
      item: 'one',
      source: 'batch',
      repair: 6000,
      resale: 26000,
      times: 40,
      revision: 0,
    );
    calls = 0;
    await expectLater(
      localInventory('甲', () async => ++calls == 1, cost: cost),
      throwsStateError,
    );
    expect((await localInventory('甲', ok)).items.single['costs'], isEmpty);
    await expectLater(localInventory('乙', ok, cost: cost), throwsStateError);
    await Future.wait([
      for (var i = 0; i < 3; i++) localInventory('甲', ok, cost: cost),
    ]);
    final saved = (await localInventory('甲', ok)).items.single;
    expect(saved['quantity'], 3);
    expect(saved['costs']['batch']['revision'], 1);
    expect(saved['costs']['batch']['repair'], 6000);
    expect(saved['uses'], isEmpty);
    await expectLater(
      localInventory(
        '甲',
        ok,
        cost: (
          item: 'one',
          source: 'batch',
          repair: 1,
          resale: 0,
          times: 0,
          revision: 0,
        ),
      ),
      throwsStateError,
    );
    expect(purchaseBasis(null), contains('成本未知'));
    expect(purchaseBasis(stock['batches'].first), contains('原单实付分摊'));
    expect((stock['batches'] as List).map((b) => batchPurchase(b)), [
      1800,
      1801,
    ]);
    await localInventory(
      '甲',
      ok,
      batch: (
        id: 'two',
        item: 'one',
        quantity: 3,
        cents: 122,
        bought: '2024-01-01',
        expires: '2030-01-01',
      ),
    );
    await localInventory(
      '甲',
      ok,
      cost: (
        item: 'one',
        source: 'two',
        repair: 8,
        resale: 0,
        times: 2,
        revision: 0,
      ),
    );
    final used = (await localInventory(
      '甲',
      ok,
      use: (id: 'take', item: 'one', batch: 'two', quantity: 1, discard: false),
    )).items.single;
    final multi = used['batches'].first;
    expect(multi['remaining'], 2);
    expect(batchPurchase(multi), 366);
    expect(purchaseBasis(multi), contains('手录单价'));
    expect(used['costs']['two']['repair'], 8);
    expect(used['costs']['batch']['repair'], 6000);
    const back = (
      discard: false,
      id: 'return',
      item: 'one',
      batch: 'batch',
      quantity: 1,
    );
    for (var i = 0; i < 2; i++) {
      final after = (await localInventory(
        '甲',
        ok,
        use: back,
        returning: true,
      )).items.single;
      expect(after['uses'].first['returned'], 1);
      expect(after['quantity'], 4);
      expect(after['batches'][1]['remaining'], 0);
    }
    await stockReceipt('甲', ok, 'r', apply: 'batch');
    expect((await localInventory('甲', ok)).items.single['quantity'], 4);
    await expectLater(localInventory('甲', ok, use: back), throwsStateError);
    await stockReceipt('甲', ok, 'r', finish: 'batch');
    expect(await stockReceipt('甲', ok, 'r'), isNull);
  });

  test('仅比较双方均填写的实付，同额和缺失不提示，零元不同于缺失', () {
    expect(purchaseDiffers(2, 2, 3601, 3601), isFalse);
    expect(purchaseDiffers(2, 2, 0, 3601), isFalse);
    expect(purchaseDiffers(2, 2, 1, 3601), isTrue);
    expect(purchaseDiffers(2, 3, 0, 0), isTrue);
    expect(purchaseDiffers(2, 0, 3601, 0), isFalse);
  });
  test('损耗按分精确计算', () {
    expect(stockLoss(null, 1), '成本未知');
    expect(stockLoss(0, 2), '损耗 ¥0.00');
    expect(stockLoss(9999999999, 99999999), '损耗 ¥9999999899000000.01');
  });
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
    Future<Map<String, dynamic>> rule(int n) async => (await localInventory(
      '甲',
      ok,
      reminder: (item: 'one', floor: n),
    )).items.last;
    final initialRule = await rule(8);
    final proposal = initialRule['proposal'] as String;
    expect(initialRule['minimum'], 8);
    expect((await rule(0))['proposal'], proposal);
    expect((await rule(8))['proposal'], proposal);
    final next = await localInventory('甲', ok, renew: proposal);
    expect(next.items.last['proposal'], isNot(proposal));
    expect(next.items.first['proposal'], isNull);
    expect(
      (await localInventory('甲', ok, renew: proposal)).items.last['proposal'],
      next.items.last['proposal'],
    );
    expect(next.items.last['quantity'], 6);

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
    StockUse use(
      String id,
      String? batch, [
      int quantity = 1,
      bool discard = false,
    ]) => (
      discard: discard,
      id: id,
      item: 'one',
      batch: batch,
      quantity: quantity,
    );
    Future<void> take(StockUse u) async {
      await localInventory('甲', ok, use: u);
    }

    final lost = use('lost-ack', 'a', 1, true);
    Future<void> loseReceipt() async {
      await take(lost);
      throw const SocketException('模拟回执丢失');
    }

    await expectLater(loseReceipt(), throwsA(isA<SocketException>()));
    await Future.wait([take(lost), take(lost)]);
    final retried = (await localInventory('甲', ok)).items.last;
    expect(retried['uses'], hasLength(1));
    await expectLater(take(use('lost-ack', 'a')), throwsStateError);
    expect(retried['quantity'], 99999998);
    await submit('refill');
    await expectLater(take(use('lost-ack', 'b', 1, true)), throwsStateError);
    await expectLater(take(use('too-many', 'a')), throwsStateError);
    await expectLater(take(use('wrong', 'missing')), throwsStateError);
    await expectLater(take(use('zero', null, 0)), throwsArgumentError);
    await expectLater(take(use('too-many', null, 7)), throwsStateError);
    calls = 0;
    await expectLater(
      localInventory('甲', () async => ++calls == 1, use: use('rollback', 'b')),
      throwsStateError,
    );
    await expectLater(localInventory('乙', ok, use: lost), throwsStateError);
    await take(use('unbatched', null, 6));
    await expectLater(take(use('over', null)), throwsStateError);
    await Future.wait([take(use('first', 'c')), take(use('second', 'c'))]);
    await take(use('first', 'c'));
    Future<bool> race(String id) async {
      try {
        await take(use(id, 'b', 1, id == 'x'));
        return true;
      } on StateError {
        return false;
      }
    }

    expect(
      (await Future.wait([race('x'), race('y')])).where((v) => v),
      hasLength(1),
    );
    final resultAfter = (await localInventory('甲', ok)).items;
    expect(resultAfter.last['quantity'], 99999990);
    expect(resultAfter.last['uses'], hasLength(5));
    expect(resultAfter.first['quantity'], 6);
    final initial = (await localInventory('丙', ok)).items.single;
    expect(initial['quantity'], 6);
    expect(initial['batches'], hasLength(1));
    final empty = (await localInventory(
      '丙',
      ok,
      use: use('empty', 'one', 6, true),
    )).items.single;
    expect(empty['quantity'], 0);
    expect(empty['batches'].single['quantity'], 6);
    expect(empty['batches'].single['remaining'], 0);
    final refill = (await localInventory(
      '丙',
      ok,
      batch: make('new'),
    )).items.single;
    expect(refill['quantity'], 1);
    expect(refill['uses'], hasLength(1));
    expect(refill['batches'], hasLength(2));
  });
}
