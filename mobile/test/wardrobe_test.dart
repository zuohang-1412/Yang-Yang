import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/diary_store.dart';

void main() {
  testWidgets('衣橱同名与往返转交', (t) async {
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
        'name': '外套',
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
    Future<void> edit(int n, String action, Map<String, String> fields) async {
      await localInventory(
        '甲',
        ok,
        unitEdit: UnitEdit('u', 'b', n, action, fields),
      );
    }

    await edit(0, '建档', {'name': '红衣', 'place': '厅', 'proof': '私人'});
    for (final id in ['哥', '妹']) {
      await wardrobe('甲', ok, member: (id, '小明'));
    }
    Future<Closet> assign(int rev, String id) =>
        wardrobe('甲', ok, assign: (('u', 1, rev), id, '冬', '110'));
    final first = await assign(0, '哥');
    expect(first.units.toString(), isNot(contains('私人')));
    Future<Closet> wear(String key, int rev) =>
        wardrobe('甲', ok, wear: (key, '哥', [('u', 1, rev)], null));
    await wear('甲一', 1);
    await assign(1, '妹');
    await assign(2, '哥');
    await expectLater(wear('迟到', 1), throwsStateError);
    final current = await wear('甲一', 1);
    expect(current.history.single['person'], '哥');
    expect(current.units.single['uses'], 1);
    expect((await wardrobe('乙', ok)).members, isEmpty);
    await localInventory(
      '甲',
      ok,
      unitEdit: UnitEdit('v', 'b', 0, '建档', {'name': '蓝裤', 'place': '厅'}),
    );
    await wardrobe('甲', ok, assign: (('v', 1, 0), '哥', '冬', '110'));
    final bytes = Uint8List.fromList([1, 2, 3]);
    final pair = [('u', 1, 3), ('v', 1, 1)];
    await wardrobe('甲', ok, wear: ('组合', '哥', pair, bytes));
    final handed = await assign(3, '妹');
    expect(handed.history.first.containsKey('photo'), false);
    expect(await outfitPhoto('甲', ok, '哥', '组合'), bytes);
    await expectLater(outfitPhoto('甲', ok, '妹', '组合'), throwsStateError);
    expect(handed.history.first['person'], '哥');
    expect(handed.history.first['snapshot'], contains('蓝裤'));
    expect(handed.units.first['person'], '妹');
    expect(handed.units.first['uses'], 2);
    await localInventory('甲', ok, unitEdit: UnitEdit('v', 'b', 1, '解除建档', {}));
    await expectLater(
      wardrobe('甲', ok, wear: ('撤销', '哥', [pair.last], null)),
      throwsStateError,
    );
    await edit(1, '借出', {'who': '小树', 'date': '2031-01-01'});
    await expectLater(wear('旧', 3), throwsStateError);
    Future<Closet> lateWear() =>
        wardrobe('甲', ok, wear: ('妹妹', '妹', [('u', 1, 4)], null));
    await expectLater(lateWear(), throwsStateError);
    await edit(2, '归还', {'date': '2026-01-01'});
    await expectLater(lateWear(), throwsStateError);
    await edit(3, '转赠', {'who': '小花'});
    await expectLater(
      wardrobe('甲', ok, wear: ('转赠', '妹', [('u', 3, 4)], null)),
      throwsStateError,
    );
    expect((await wardrobe('甲', ok)).history.length, 2);
    await localInventory(
      '甲',
      ok,
      add: {
        'id': 'stroller',
        'name': '童车',
        'location': '厅',
        'unit': '辆',
        'quantity': 1,
      },
      batch: (
        item: 'stroller',
        id: 'stroller',
        quantity: 1,
        bought: '2020-01-01',
        expires: '2035-01-01',
        cents: 9900,
      ),
    );
    Future<Map> cart(
      int revision,
      String action,
      Map<String, String> fields,
    ) async {
      final result = await localInventory(
        '甲',
        ok,
        unitEdit: UnitEdit('cart', 'stroller', revision, action, fields),
      );
      final item = result.items.singleWhere((row) => row['id'] == 'stroller');
      final batch = item['batches'].single;
      expect(batch['id'], 'stroller');
      expect(batch['cents'], 9900);
      expect(batch['units'].single['id'], 'cart');
      expect(batch['units'].single['proof'], '私人票据');
      return item;
    }

    await cart(0, '建档', {'name': '童车', 'place': '厅', 'proof': '私人票据'});
    expect(
      (await cart(1, '借出', {'who': '小树', 'date': '2031-01-01'}))['quantity'],
      1,
    );
    await cart(2, '归还', {'date': '2026-01-01'});
    final gifted = await cart(3, '转赠', {'who': '小花'});
    expect(gifted['quantity'], 0);
    expect(gifted['batches'].single['units'].single['history'], contains('小花'));
    expect((await localInventory('乙', ok)).items, isEmpty);
    await localInventory('甲', ok, mask: true);
    await expectLater(outfitPhoto('甲', ok, '哥', '组合'), throwsStateError);
    await expectLater(wardrobe('甲', ok), throwsStateError);
  });
}
