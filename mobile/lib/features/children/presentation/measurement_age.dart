import 'dart:math';

import 'package:material_ui/material_ui.dart';

String measurementDay(String fact) => fact.split(' ').first.split('T').first;

DateTime? _day(String s) {
  if (!RegExp(r'^[1-9]\d{3}-\d\d-\d\d$').hasMatch(s)) return null;
  final d = DateTime.tryParse('${s}T00:00:00Z');
  return d?.toIso8601String().split('T').first == s ? d : null;
}

// 始终锚定原日，短月截到月末，次月恢复。
DateTime _anchor(DateTime d, int n) => DateTime.utc(
  d.year,
  d.month + n,
  min(d.day, DateTime.utc(d.year, d.month + n + 1, 0).day),
);

String? ageAt(String origin, String day) {
  final start = _day(origin), end = _day(day);
  if (start == null || end == null || end.isBefore(start)) return null;
  var months = (end.year - start.year) * 12 + end.month - start.month;
  if (_anchor(start, months).isAfter(end)) months--;
  return '$months个月${end.difference(_anchor(start, months)).inDays}天';
}

String? corrected(
  String birth,
  String due,
  String source,
  String date,
  String day, {
  DateTime? now,
}) {
  final local = now ?? DateTime.now();
  final b = _day(birth), d = _day(due), s = _day(date), m = _day(day);
  if (b == null ||
      d == null ||
      s == null ||
      m == null ||
      source.trim().isEmpty ||
      s.isAfter(DateTime.utc(local.year, local.month, local.day)) ||
      !m.isBefore(_anchor(b, 24))) {
    return null;
  }
  final early = d.difference(b).inDays;
  if (early <= 3 * 7 || early >= 40 * 7) return null;
  return ageAt(due, day);
}

class MeasurementAge extends StatefulWidget {
  const MeasurementAge(this.day, {super.key});
  final String day;
  @override
  State<MeasurementAge> createState() => _AgeState();
}

class _AgeState extends State<MeasurementAge> {
  String birth = '', due = '', source = '', date = '';
  bool enabled = false;
  Widget field(String label, ValueChanged<String> change) => TextField(
    key: ValueKey(label),
    enableSuggestions: false,
    autocorrect: false,
    decoration: InputDecoration(labelText: label),
    onChanged: (v) => setState(() => change(v.trim())),
  );
  @override
  Widget build(BuildContext context) {
    final actual = ageAt(birth, widget.day);
    final extra = enabled
        ? corrected(birth, due, source, date, widget.day)
        : null;
    return SizedBox(
      width: 300,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          Text('测量日 ${widget.day} · 仅本次查看，关闭即清除'),
          const Text('日期格式 YYYY-MM-DD，请按资料核对'),
          field('出生日期', (v) => birth = v),
          Text(actual == null ? '请核对出生日期，不能晚于测量日' : '实际年龄 $actual'),
          TextButton(
            onPressed: () => setState(() {
              enabled = !enabled;
              due = source = date = '';
            }),
            child: Text(enabled ? '关闭矫正月龄' : '已核对早产资料，显示矫正月龄'),
          ),
          if (enabled) ...[
            const Text('仅供早产儿到预产期后、实足两岁前回看发育。按预产期起算，不用于诊断或曲线匹配。'),
            field('预产期', (v) => due = v),
            field('资料来源', (v) => source = v),
            field('资料日期', (v) => date = v),
            Text(
              extra == null
                  ? '资料不全、日期有误或不在适用范围'
                  : '矫正月龄 $extra\n来源：$source · $date',
            ),
          ],
        ],
      ),
    );
  }
}
