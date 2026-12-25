import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

class GrowthTrend extends StatelessWidget {
  const GrowthTrend(this.entries, this.open, {super.key});
  final List<GrowthRecord> entries;
  final ValueChanged<GrowthRecord> open;

  @override
  Widget build(BuildContext context) {
    // 只接受服务端手录格式。旧版 height/weight 只有登记时间。
    final rows = <({GrowthRecord row, DateTime time, int index})>[];
    for (final (index, row) in entries.indexed) {
      if (row.activity != 'measurement') continue;
      final time = DateTime.tryParse(row.fact.split(' ').first);
      if (time != null && time.isUtc) {
        rows.add((row: row, time: time, index: index));
      }
    }
    rows.sort((a, b) {
      final order = a.time.compareTo(b.time);
      return order == 0 ? a.index.compareTo(b.index) : order;
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('按实测时间从早到晚等距排列，同一时刻逐笔显示。点圆点查看原记录。'),
        for (final unit in ['cm', 'kg'])
          _Series(unit, [
            for (final item in rows)
              if (RegExp(' ([0-9]+(?:[.][0-9]+)?) $unit')
                      .firstMatch(item.row.fact)
                  case final match?)
                (row: item.row, raw: match[1]!),
          ], open),
      ],
    );
  }
}

typedef _Point = ({GrowthRecord row, String raw});

class _Series extends StatelessWidget {
  const _Series(this.unit, this.points, this.open);
  final String unit;
  final List<_Point> points;
  final ValueChanged<GrowthRecord> open;
  @override
  Widget build(BuildContext context) {
    final label = unit == 'cm' ? '身高' : '体重';
    if (points.isEmpty) return Text('$label · 暂无实测');
    final values = points.map((p) => double.parse(p.raw)).toList();
    final low = values.reduce(math.min), high = values.reduce(math.max);
    final color = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$label · ${points.length} 个实测点',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        LayoutBuilder(
          builder: (context, box) {
            final step = math.max(94.0, box.maxWidth / points.length);
            final dots = [
              for (final (i, v) in values.indexed)
                Offset(
                  (i + 0.5) * step,
                  high == low ? 58 : 92 - 68 * (v - low) / (high - low),
                ),
            ];
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Column(
                children: [
                  SizedBox(
                    width: step * points.length,
                    height: 116,
                    child: CustomPaint(
                      painter: _Line(dots, color),
                      child: Stack(
                        children: [
                          for (final (i, dot) in dots.indexed)
                            Positioned(
                              left: dot.dx - 24,
                              top: dot.dy - 24,
                              width: 48,
                              height: 48,
                              child: IconButton(
                                key: ValueKey('$unit-$i'),
                                tooltip:
                                    '$label ${points[i].raw} $unit · ${points[i].row.fact.split(" ").first}',
                                onPressed: () => open(points[i].row),
                                icon: Icon(
                                  Icons.circle,
                                  size: 16,
                                  color: color,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (final p in points)
                        SizedBox(
                          width: step,
                          child: Text(
                            '${p.raw} $unit\n${p.row.fact.substring(0, 10)}\n${p.row.fact.substring(11, 16)}',
                            textAlign: TextAlign.center,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _Line extends CustomPainter {
  _Line(this.dots, this.color);
  final List<Offset> dots;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = 2;
    for (var i = 1; i < dots.length; i++) {
      canvas.drawLine(dots[i - 1], dots[i], pen);
    }
  }

  @override
  bool shouldRepaint(_Line old) => old.color != color || old.dots != dots;
}
