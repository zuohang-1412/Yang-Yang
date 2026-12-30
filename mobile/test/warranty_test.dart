import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  testWidgets('R19 单件借还和转赠', (t) async {
    final dir = createLocalRecordFixture();
    addTearDown(() => dir.deleteSync(recursive: true));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('yangyang/epoch'),
      (call) async => dir.path,
    );
    final alarms = <String, int>{};
    var failNext = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(clipChannel, (
      call,
    ) async {
      if (call.method == 'authorized') return true;
      if (call.method == 'cardReminders') return alarms;
      if (call.method == 'setCard') {
        if (failNext) {
          failNext = false;
          return false;
        }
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
    for (final id in ['b']) {
      await localInventory(
        '甲',
        ok,
        batch: (
          item: 'a',
          id: id,
          quantity: 2,
          bought: '2020-01-01',
          expires: '2035-01-01',
          cents: 5,
        ),
      );
    }
    Future<Map<String, dynamic>> read() async =>
        (await localInventory('甲', ok)).items.single;
    Future<void> act(
      String id,
      int rev,
      String action, [
      Map<String, String> fields = const {},
    ]) async {
      await localInventory(
        '甲',
        ok,
        unitEdit: UnitEdit(id, 'b', rev, action, fields),
      );
    }

    for (final i in [0, 1]) {
      await localInventory(
        '甲',
        ok,
        change: (
          batch: 'b',
          revision: i,
          remaining: 2,
          date: '2025-01-0${i + 1}',
          life: 10,
          lead: -1,
          undo: '',
        ),
      );
    }
    final opened = (await read())['batches'].single['openings'];
    await expectLater(
      act('one', 0, '建档', {'name': '一号', 'place': '厅'}),
      throwsStateError,
    );
    await act('one', 0, '建档', {
      'place': '厅',
      'name': '一号',
      'opening': opened.first['id'],
      'care': '2035-05-01',
      'lead': '2',
    });
    await act('one', 1, '借出', {'who': '小树', 'date': '2031-01-01'});
    await expectLater(
      act('two', 0, '建档', {
        'place': '厅',
        'name': '二号',
        'opening': opened.first['id'],
      }),
      throwsStateError,
    );
    await act('two', 0, '建档', {
      'place': '厅',
      'name': '二号',
      'opening': opened.last['id'],
      'care': '2035-05-01',
      'proof': '不随通知展示',
    });
    await act('two', 1, '维修', {'note': '换线'});
    await act('two', 2, '移动单件', {'to': '柜'});
    expect((await read())['places'], {'厅': 2, '柜': 1});
    expect(
      alarms[stockAlarmKey('甲', 'two', 'care')],
      DateTime(2035, 5, 1, 9).millisecondsSinceEpoch,
    );
    Future<String?> notice(String id, {String user = '甲'}) async {
      final items = (await localInventory(
        '甲',
        ok,
        omitPhotos: true,
        reminderKey: stockAlarmKey('甲', id, 'care'),
      )).items;
      expect(items.toString(), isNot(contains('不随通知展示')));
      return unitReminderDetail(
        user,
        items.single['batches'].single,
        stockAlarmKey('甲', id, 'care'),
        DateTime(2035, 5, 1, 9),
      );
    }

    expect(await notice('one'), '一号 · 保养日 · 2035-05-01');
    expect(await notice('two'), '二号 · 保养日 · 2035-05-01');
    expect(await notice('two', user: '乙'), isNull);
    Future<void> gift() => act('two', 3, '转赠', {'who': '小花'});
    await Future.wait([gift(), gift()]);
    expect(await notice('two'), isNull);
    expect(await notice('one'), '一号 · 保养日 · 2035-05-01');
    await localInventory('甲', ok, mask: true);
    expect(await notice('one'), isNull);
    await localInventory('甲', ok, mask: false);
    for (final mode in [0, 1, 2]) {
      await expectLater(
        localInventory(
          '甲',
          ok,
          use: (
            item: 'a',
            batch: 'b',
            id: 'use',
            quantity: 1,
            discard: mode == 1,
          ),
          returning: mode == 2,
        ),
        throwsStateError,
      );
    }
    final row = await read();
    expect(row['batches'].single['openings'].single['id'], opened.first['id']);
    expect(alarms[stockAlarmKey('甲', 'two', 'care')], 0);
    await expectLater(
      placeStock(
        '甲',
        ok,
        item: 'a',
        request: 'loss',
        revision: row['revision'],
        from: '',
        to: '厅',
        quantity: 0,
        labels: '',
      ),
      throwsStateError,
    );
    await expectLater(
      act('one', 2, '归还', {'date': '2099-01-01'}),
      throwsStateError,
    );
    expect((await read())['batches'].single['units'].first['state'], '借出');
    expect(row['quantity'], 2);
    expect(row['uses'], isEmpty);
    expect(row['batches'].single['remaining'], 1);
    expect(row['batches'].single['units'].last['history'], contains('换线'));
    expect(
      alarms[stockAlarmKey('甲', 'one', 'care')],
      DateTime(2035, 4, 29, 9).millisecondsSinceEpoch,
    );
    await act('one', 2, '归还', {
      'date': DateTime.now().toIso8601String().substring(0, 10),
    });
    await act('one', 3, '借出', {'who': '小花', 'date': '2031-01-01'});
    await act('one', 2, '归还', {
      'date': DateTime.now().toIso8601String().substring(0, 10),
    });
    await expectLater(act('one', 4, '转赠', {'who': '小树'}), throwsStateError);
    final change = UnitEdit('one', 'b', 4, '保存', {
      'name': '一号',
      'care': '2036-01-03',
      'lead': '1',
      'proof': '私有凭证',
    });
    var calls = 0;
    await expectLater(
      localInventory('甲', () async => ++calls == 1, unitEdit: change),
      throwsStateError,
    );
    failNext = true;
    await localInventory('甲', ok, unitEdit: change);
    expect(stockIssues, contains('甲'));
    await localInventory('甲', ok, unitEdit: change);
    expect(
      alarms[stockAlarmKey('甲', 'one', 'care')],
      DateTime(2036, 1, 2, 9).millisecondsSinceEpoch,
    );
    expect(stockIssues, isNot(contains('甲')));
    expect(
      (await localInventory('甲', ok, omitPhotos: true)).items.toString(),
      isNot(contains('私有凭证')),
    );
    await act('one', 5, '保存', {'name': '一号'});
    expect(alarms[stockAlarmKey('甲', 'one', 'care')], 0);
    expect(
      (await localInventory('甲', ok, mask: true)).items.toString(),
      isNot(contains('一号')),
    );
  });

  for (final mode in ['领用', '丢弃', '退货', '盘亏']) {
    testWidgets('同批 $mode 只关闭未绑定件', (t) async {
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
          'quantity': 2,
        },
        batch: (
          item: 'a',
          id: 'a',
          quantity: 2,
          bought: '2020-01-01',
          expires: '2035-01-01',
          cents: 5,
        ),
      );

      Future<Map<String, dynamic>> read() async =>
          (await localInventory('甲', ok)).items.single;
      for (final i in [0, 1]) {
        await localInventory(
          '甲',
          ok,
          change: (
            batch: 'a',
            revision: i,
            remaining: 2,
            date: '2025-02-0${i + 1}',
            life: 5,
            lead: -1,
            undo: '',
          ),
        );
      }
      final first = (await read())['batches'].single['openings'].first['id'];
      await localInventory(
        '甲',
        ok,
        unitEdit: UnitEdit('one', 'a', 0, '建档', {
          'name': '一号',
          'place': '厅',
          'opening': first,
        }),
      );
      await localInventory(
        '甲',
        ok,
        unitEdit: UnitEdit('one', 'a', 1, '借出', {
          'who': '小树',
          'date': '2031-01-01',
        }),
      );
      if (mode == '盘亏') {
        await placeStock(
          '甲',
          ok,
          item: 'a',
          request: 'loss',
          revision: (await read())['revision'],
          from: '',
          to: '厅',
          quantity: 1,
          labels: '',
        );
      } else {
        await localInventory(
          '甲',
          ok,
          use: (
            item: 'a',
            batch: 'a',
            id: 'u',
            quantity: 1,
            discard: mode == '丢弃',
          ),
          returning: mode == '退货',
        );
      }
      final row = await read();
      expect(row['places'], {'厅': 1});
      expect(row['batches'].single['openings'].single['id'], first);
      expect(row['batches'].single['units'].single['state'], '借出');
    });
  }
}
