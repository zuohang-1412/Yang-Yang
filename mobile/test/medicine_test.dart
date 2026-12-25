import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/medicine.dart';

void main() {
  test('本地自然日含首尾，日期缺失或无效不推算', () {
    final now = DateTime(2028, 2, 29, 23, 59);
    for (final entry in {
      '': '日期待核对',
      '2028-02-30': '日期待核对',
      '2028-02-28': '已过期',
      '2028-02-29': '今日到期',
      '2028-03-01': '临期 · 还有 1 天',
      '2028-03-30': '临期 · 还有 30 天',
      '2028-03-31': '距到期超过 30 天',
    }.entries) {
      expect(expiryStatus(entry.key, now), entry.value);
    }
  });
  testWidgets('灰度按批显示，重复回包仅一次，跨年午夜自动刷新', (t) async {
    var now = DateTime(2027, 12, 31, 23, 59, 59);
    MedicineBatch batch(String lot, String expiry) => MedicineBatch(
      request: lot,
      name: '样本',
      specification: '10片',
      lot: lot,
      location: '上层',
      unit: '片',
      thousandths: 1000,
      expiry: expiry,
    );
    final a = batch('A', '2027-12-31');
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.from(
          colorScheme: const ColorScheme.light(primary: Colors.black),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: BatchList([
              a,
              a,
              batch('B', '2028-01-01'),
              batch('C', ''),
            ], clock: () => now),
          ),
        ),
      ),
    );
    expect(find.textContaining('今日到期'), findsOneWidget);
    expect(find.textContaining('临期 · 还有 1 天'), findsOneWidget);
    now = DateTime(2028);
    await t.pump(const Duration(seconds: 1));
    expect(find.text('样本 · 10片\n已过期'), findsOneWidget);
    expect(find.textContaining('今日到期'), findsOneWidget);
    expect(find.textContaining('日期待核对'), findsOneWidget);
    expect(find.textContaining('临期 ·'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  test('有效期只采纳单一完整标签', () {
    expect(expiryCandidate('有效期至：2028年02月29日'), '2028-02-29');
    for (final s in [
      '',
      '生产日期 2028-02-29',
      'EXP 2027-02-29',
      'EXP 2028-02-??',
      'EXP 2028-02-29\nEXP 2029-02-28',
      'EXP 2028-02',
      'EXP 2028-13-01',
    ]) {
      expect(expiryCandidate(s), '', reason: s);
    }
  });
  test('精确计量', () {
    for (final s in ['0.001', '1.01', '10', '999999999.999']) {
      expect(balance(medicineAmount(s, '毫升')), s);
    }
    for (final s in ['0', '-1', '0.5', '1e2', '1000000000', '1.0001']) {
      expect(medicineAmount(s, '片'), 0);
    }
  });
}
