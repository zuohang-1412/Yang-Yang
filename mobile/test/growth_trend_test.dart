import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yangyang/api/client.g.dart';
import 'package:yangyang/features/children/presentation/growth_trend.dart';

void main() {
  testWidgets('只连实测点，跨偏移排序，重叠记录各可点选，缺项不补零', (t) async {
    GrowthRecord row(String time, String cm, String who) => GrowthRecord(
      activity: 'measurement',
      createdAt: '2026-01-01T00:00Z',
      fact: '$time · 手录 · 身高 $cm cm · 体重 未记录',
      targets: [],
      incoming: false,
      recorder: who,
    );
    final rows = [
      row('2025-01-01T06:00-05:00', '101', '甲'),
      row('2025-01-01T09:00+08:00', '100.0', '乙'),
      row('2025-01-01T09:00+08:00', '100.0', '丙'),
      const GrowthRecord(
        activity: 'height',
        fact: '身高 99 cm',
        createdAt: '2025-01-01T00:00Z',
        targets: [],
        incoming: false,
      ),
    ];
    final selected = <String>[];
    Future<void> show(List<GrowthRecord> records) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GrowthTrend(records, (r) => selected.add(r.recorder)),
        ),
      ),
    );
    await show(rows);
    for (var i = 0; i < 3; i++) {
      await t.tap(find.byKey(ValueKey('cm-$i')));
    }
    expect(selected, ['乙', '丙', '甲']);
    expect(find.text('体重 · 暂无实测'), findsOneWidget);
    expect(find.byKey(const ValueKey('cm-3')), findsNothing);
    await show(rows.take(1).toList());
    expect(find.text('身高 · 1 个实测点'), findsOneWidget);
    await show([]);
    expect(find.text('身高 · 暂无实测'), findsOneWidget);
  });
}
