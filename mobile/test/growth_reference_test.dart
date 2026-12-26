import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/features/children/presentation/growth_reference.dart';
import 'package:yangyang/features/children/presentation/growth_trend.dart';
import 'package:yangyang/features/children/presentation/who_data.dart';

void main() {
  test('观察文字不能生成实测点，头围不串身高', () {
    const fact =
        '2025-01-01T00:00+08:00 · 手录 · 身高 未记录 · 体重 未记录 · 头围 42.0 cm · 发育观察 a · 身高 90 cm · 体重 1 kg';
    expect(growthValue(fact, 'cm'), isNull);
    expect(growthValue(fact, 'kg'), isNull);
    expect(growthValue(fact, 'head'), '42.0');
  });
  test('八张 WHO 表的月龄范围与分位顺序', () {
    expect(whoPercentiles.length, 8);
    for (final e in whoPercentiles.entries) {
      expect(
        e.value.length,
        e.key.endsWith('0_2')
            ? 25
            : e.key.endsWith('2_5')
            ? 37
            : 61,
      );
      for (final row in e.value) {
        expect(row[0], lessThan(row[1]));
        expect(row[1], lessThan(row[2]));
      }
    }
  });
  testWidgets('24 月龄按明确选择切换卧位、站立和体重，缺分组不对照', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GrowthReference('时间 · 手录 · 身高 89.0 cm · 体重 12.300 kg'),
          ),
        ),
      ),
    );
    Future<void> tap(String name) async {
      await t.tap(find.text(name));
      await t.pumpAndSettle();
    }

    await t.enterText(find.byType(TextField), '24');
    await tap('站立身高');
    expect(find.textContaining('P50'), findsNothing);
    await tap('男童');
    expect(find.textContaining('P50 87.1 cm'), findsOneWidget);
    await tap('卧位身长');
    expect(find.textContaining('P50 87.8 cm'), findsOneWidget);
    await tap('体重 · 脱鞋轻衣称重');
    expect(find.textContaining('实测 12.300 kg'), findsOneWidget);
    await t.enterText(find.byType(TextField), '24.5');
    await t.pumpAndSettle();
    expect(find.textContaining('P50'), findsNothing);
  });
}
