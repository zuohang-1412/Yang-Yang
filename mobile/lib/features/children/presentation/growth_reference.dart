import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'growth_trend.dart';
import 'who_data.dart';

const _methods = [
  ('cm', '卧位身长', 'lhfa', 'length-height-for-age', 0, 24),
  ('cm', '站立身高', 'lhfa', 'length-height-for-age', 24, 60),
  ('kg', '体重 · 脱鞋轻衣称重', 'wfa', 'weight-for-age', 0, 60),
  ('head', '头围 · 软尺量最大枕额周径', 'hcfa', 'head-circumference-for-age', 0, 60),
];

class GrowthReference extends StatefulWidget {
  const GrowthReference(this.fact, {super.key});
  final String fact;
  @override
  State<GrowthReference> createState() => _ReferenceState();
}

class _ReferenceState extends State<GrowthReference> {
  String? group;
  int? month, index;
  @override
  Widget build(BuildContext context) {
    final available = [
      for (final (i, m) in _methods.indexed)
        if (growthValue(widget.fact, m.$1) != null) i,
    ];
    if (available.isEmpty) return const SizedBox.shrink();
    final m = index == null ? null : _methods[index!];
    final age = month;
    final sex = group;
    return SizedBox(
      width: 300,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          const Text(
            'WHO 儿童生长标准 · 2026-12-26 复核\n出生至 5 岁，按原表整月点对照。请核实实测当日月龄、分组及测法，不确定请跳过。仅供参考，不作诊断。',
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final e in const {'girls': '女童', 'boys': '男童'}.entries)
                ChoiceChip(
                  label: Text(e.value),
                  selected: group == e.key,
                  onSelected: (_) => setState(() => group = e.key),
                ),
            ],
          ),
          for (final i in available)
            ChoiceChip(
              label: Text(_methods[i].$2),
              selected: index == i,
              onSelected: (_) => setState(() => index = i),
            ),
          TextField(
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '实测时月龄（出生填 0）'),
            onChanged: (v) => setState(
              () => month = RegExp(r'^(0|[1-9][0-9]?)$').hasMatch(v)
                  ? int.parse(v)
                  : null,
            ),
          ),
          if (m != null) ...[
            Text(
              '${m.$2} · ${m.$5}–${m.$6} 月\nwww.who.int/tools/child-growth-standards/standards/${m.$4}',
            ),
            if (age == null || age < m.$5 || age > m.$6)
              const Text('请核对整月数和适用范围')
            else if (sex != null)
              Builder(
                builder: (_) {
                  final key = '${m.$3}_${sex}_p_${m.$5 ~/ 12}_${m.$6 ~/ 12}';
                  final rows = whoPercentiles[key]!;
                  final pos = age - m.$5;
                  final raw = growthValue(widget.fact, m.$1)!;
                  final unit = m.$1 == 'kg' ? 'kg' : 'cm';
                  return Column(
                    children: [
                      Text(
                        'tab_$key.xlsx · $age 月\n实测 $raw $unit\nP3 ${rows[pos][0]} $unit · P50 ${rows[pos][1]} $unit · P97 ${rows[pos][2]} $unit',
                      ),
                      const Text('从下至上为 P3、P50、P97，圆点为本次实测'),
                      SizedBox(
                        width: double.infinity,
                        height: 140,
                        child: CustomPaint(
                          painter: _Percentiles(
                            rows,
                            pos,
                            double.parse(raw),
                            Theme.of(context).colorScheme,
                          ),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [Text('${m.$5} 月'), Text('${m.$6} 月')],
                      ),
                    ],
                  );
                },
              ),
          ],
        ],
      ),
    );
  }
}

class _Percentiles extends CustomPainter {
  _Percentiles(this.rows, this.pos, this.value, this.colors);
  final List<List<double>> rows;
  final int pos;
  final double value;
  final ColorScheme colors;
  @override
  void paint(Canvas canvas, Size size) {
    final lo = math.min(value, rows.first.first),
        hi = math.max(value, rows.last.last);
    Offset spot(int i, double v) => Offset(
      6 + (size.width - 12) * i / (rows.length - 1),
      6 + (size.height - 12) * (hi - v) / (hi - lo),
    );
    final pen = Paint()..strokeWidth = 2;
    for (var j = 0; j < 3; j++) {
      pen.color = j == 1 ? colors.primary : colors.outline;
      for (var i = 1; i < rows.length; i++) {
        canvas.drawLine(spot(i - 1, rows[i - 1][j]), spot(i, rows[i][j]), pen);
      }
    }
    canvas.drawCircle(spot(pos, value), 5, pen..color = colors.onSurface);
  }

  @override
  bool shouldRepaint(_Percentiles old) =>
      old.rows != rows ||
      old.pos != pos ||
      old.value != value ||
      old.colors != colors;
}
