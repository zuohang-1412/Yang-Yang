import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';

class MeasurementDialog extends StatefulWidget {
  const MeasurementDialog(this.card, this.accept, {super.key});
  final GrowthCard card;
  final ValueChanged<MeasurementInput> accept;

  @override
  State<MeasurementDialog> createState() => _MeasurementState();
}

class _MeasurementState extends State<MeasurementDialog> {
  final now = DateTime.now();
  late String date = now.toString().substring(0, 10);
  late String time = now.toString().substring(11, 16);
  String cm = '', kg = '', head = '', note = '';
  String? error;
  MeasurementInput? preview;
  bool sent = false;

  void check() {
    final raw = '${date}T$time';
    final at = DateTime.tryParse(raw);
    if (at == null ||
        at.year < 1900 ||
        at.isAfter(DateTime.now()) ||
        at.toIso8601String().substring(0, 16) != raw) {
      setState(() => error = '请核对日期和时间（1900 年起，不能晚于现在）');
      return;
    }
    bool valid(String s, int limit, int places) =>
        s.isEmpty ||
        (RegExp('^(?:0|[1-9][0-9]{0,2})(?:[.][0-9]{1,$places})?\$')
                .hasMatch(s) &&
            double.parse(s) > 0 &&
            double.parse(s) <= limit);
    if (cm.isEmpty && kg.isEmpty && head.isEmpty && note.isEmpty ||
        !valid(head, 100, 1) ||
        !valid(cm, 300, 1) ||
        !valid(kg, 500, 3)) {
      setState(
        () => error = '至少填一项实测或观察。数值须为正，头围最多 100 厘米（1 位小数）。身高最多 300 厘米（1 位小数），体重最多 500 千克（3 位小数）。',
      );
      return;
    }
    if (note.runes.length > 20) {
      setState(() => error = '观察最多 20 个字');
      return;
    }
    final offset = at.timeZoneOffset.inMinutes;
    String two(int v) => v.toString().padLeft(2, '0');
    final zone =
        '${offset < 0 ? "-" : "+"}${two(offset.abs() ~/ 60)}:${two(offset.abs() % 60)}';
    setState(() {
      error = null;
      preview = MeasurementInput(
        requestId: const Uuid().v4(),
        ticket: widget.card.ticket,
        measured: '$raw$zone',
        cm: cm,
        kg: kg,
        headCm: head,
        observation: note,
        confirmed: true,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = preview;
    Widget field(String label, String value, ValueChanged<String> update) =>
        TextFormField(
          initialValue: value,
          decoration: InputDecoration(labelText: label),
          onChanged: (v) => update(v.trim()),
        );
    return AlertDialog(
      scrollable: true,
      title: Text('${widget.card.child} · 成长记录'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${widget.card.family} · 本家可见：${widget.card.viewers}'),
          if (item == null) ...[
            field('测量日期 YYYY-MM-DD', date, (v) => date = v),
            field('本地时间 HH:mm', time, (v) => time = v),
            field('身高（厘米）', cm, (v) => cm = v),
            field('体重（千克）', kg, (v) => kg = v),
            field('头围（厘米）', head, (v) => head = v),
            field('发育观察（20 字内）', note, (v) => note = v),
            if (error != null) Text(error!),
          ] else ...[
            Text(item.measured),
            Text(
              '身高 ${cm.isEmpty ? "未记录" : "$cm cm"} · 体重 ${kg.isEmpty ? "未记录" : "$kg kg"}',
            ),
            if (head.isNotEmpty) Text('头围 $head cm'),
            if (note.isNotEmpty) Text('发育观察 $note'),
            const Text('请确认单位是厘米和千克。米、斤或克需先换算。'),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        if (item != null)
          TextButton(
            onPressed: () => setState(() => preview = null),
            child: const Text('修改'),
          ),
        FilledButton(
          key: ValueKey(item == null),
          onPressed: item == null
              ? check
              : () {
                  if (sent) return;
                  sent = true;
                  widget.accept(item);
                  Navigator.pop(context, true);
                },
          child: Text(item == null ? '核对单位' : '确认记录'),
        ),
      ],
    );
  }
}
