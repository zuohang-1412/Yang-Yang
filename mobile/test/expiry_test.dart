import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

import 'package:yangyang/features/expiry.dart';

void main() {
  test('仅天数、未开封与库存合并，排除退货、损耗和未来', () {
    final today = DateTime(2026, 12, 30, 12);
    final row = <String, dynamic>{
      'quantity': 5,
      'batches': [
        {'remaining': 5, 'opened': 2},
      ],
      'days': 3,
      'uses': <Map<String, dynamic>>[],
    };
    expect(stockAdvice(row, today).count, 0);
    for (final (offset, loss, returned) in [
      (0, 0, 1),
      (0, 1, 0),
      (1, 0, 0),
      (0, 0, 0),
    ]) {
      row['uses'].add({
        'used_ms': today.millisecondsSinceEpoch + offset,
        'quantity': 2,
        'discarded': loss,
        'returned': returned,
      });
    }
    expect(stockAdvice(row, today).count, 2);
    row['minimum'] = 4;
    expect(stockAdvice(row, today).count, 2);
    row['minimum'] = 8;
    row['sealed'] = 7;
    expect(stockAdvice(row, today).count, 4);
  });

  testWidgets('R18 同批多件、分布、重试、失权及按天数采购', (t) async {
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
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'a',
        'name': '纸巾',
        'location': '厅',
        'unit': '包',
        'quantity': 1,
      },
    );
    for (final id in ['b', 'c']) {
      await localInventory(
        '甲',
        ok,
        batch: (
          item: 'a',
          id: id,
          quantity: 3,
          bought: '2020-01-01',
          expires: '2035-01-01',
          cents: 5,
        ),
      );
    }
    Future<Map<String, dynamic>> read() async =>
        (await localInventory('甲', ok)).items.single;
    final original = await read();
    await placeStock(
      '甲',
      ok,
      item: 'a',
      request: 'move',
      revision: original['revision'],
      from: '厅',
      to: '柜',
      quantity: 2,
      labels: '',
    );
    final before = await read();
    Future<void> open(int rev, int life, Future<bool> Function() verify) async {
      await localInventory(
        '甲',
        verify,
        change: (
          batch: 'b',
          revision: rev,
          remaining: 3,
          date: '2021-01-01',
          life: life,
          lead: 1,
          undo: '',
        ),
      );
    }

    var checks = 0;
    await expectLater(open(0, 1, () async => ++checks == 1), throwsStateError);
    await Future.wait([
      open(0, 1, ok),
      expectLater(open(0, 1, ok), throwsStateError),
    ]);
    await open(1, 5, ok);
    final after = await read();
    expect(after['places'], before['places']);
    expect(after['quantity'], 7);
    expect(after['batches'].first['opened'], 2);
    expect(after['batches'].last['opened'], 0);
    expect(expiryEnd(after['batches'].first), '2021-01-01');
    for (var i = 0; i < 2; i++) {
      await localInventory(
        '甲',
        ok,
        use: (item: 'a', batch: 'b', id: 'one', quantity: 1, discard: false),
      );
    }
    final item = (await localInventory(
      '甲',
      ok,
      limits: (item: 'a', days: 8, sealed: 0),
    )).items.single;
    expect(item['quantity'], 6);
    expect(expiryEnd(item['batches'].first), '2021-01-05');
    expect(stockAdvice(item, DateTime.now()).count, 3);
    await localInventory(
      '甲',
      ok,
      draft: (
        proposal: item['proposal'] as String,
        floor: 0,
        quantity: 6,
        count: 3,
        batches: restockBatches(item['batches']),
      ),
    );
    expect((await read())['quantity'], 6);
    await localInventory(
      '甲',
      ok,
      use: (item: 'a', batch: 'b', id: 'discard', quantity: 2, discard: true),
    );
    expect(
      expiryNotice((await read())['batches'].first, DateTime.now()),
      isNull,
    );
    expect(alarms[stockAlarmKey('甲', 'b', 'end')], 0);
    expect((await read())['batches'].first['durations'], hasLength(1));
    Future<void> configure(int rev, int lead) async {
      await localInventory(
        '甲',
        ok,
        change: (
          batch: 'c',
          revision: rev,
          remaining: 3,
          date: '',
          life: 0,
          lead: lead,
          undo: '',
        ),
      );
    }

    await configure(0, 3);
    expect(
      alarms[stockAlarmKey('甲', 'c', 'end')],
      DateTime(2035, 1, 1, 9).millisecondsSinceEpoch,
    );
    expect(
      alarms[stockAlarmKey('甲', 'c', 'soon')],
      DateTime(2034, 12, 29, 9).millisecondsSinceEpoch,
    );
    await configure(1, -1);
    expect(alarms[stockAlarmKey('甲', 'c', 'end')], 0);
    expect(alarms[stockAlarmKey('甲', 'c', 'soon')], 0);
    expect((await localInventory('乙', ok)).items, isEmpty);
  });

  test('到期日全天可见，过期后及撤销均按当前批次核对', () {
    final b = <String, dynamic>{
      'lead': 0,
      'remaining': 1,
      'expires': '2030-03-01',
      'openings': [
        {'date': '2028-02-28', 'life': 2},
      ],
    };
    for (final hour in [8, 9, 18]) {
      expect(expiryNotice(b, DateTime(2028, 2, 29, hour)), contains('今日到期'));
    }
    expect(expiryNotice(b, DateTime(2028, 3, 1)), contains('已过期'));
    b['openings'] = [];
    expect(expiryNotice(b, DateTime(2028, 3, 1)), isNull);
    expect(
      stockAlarmKey('甲', 'b', 'soon'),
      isNot(stockAlarmKey('乙', 'b', 'soon')),
    );
    expect(
      stockAlarmKey('甲', 'b', 'end'),
      isNot(stockAlarmKey('甲', 'c', 'end')),
    );
  });
}
