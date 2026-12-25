import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../api/client.g.dart';

class VaccinationDialog extends StatefulWidget {
  const VaccinationDialog(this.card, this.save, {super.key});
  final GrowthCard card;
  final ValueChanged<VaccinationInput> save;
  @override
  State<VaccinationDialog> createState() => _VaccinationState();
}

class _VaccinationState extends State<VaccinationDialog> {
  final fields = List.filled(4, '');
  String? error;
  void submit() {
    final [project, number, given, clinic] = fields;
    final dose = int.tryParse(number);
    final date = DateTime.tryParse(given);
    final today = DateTime.now().toUtc().add(const Duration(hours: 8));
    final fact = '$project 第 $dose 剂 · $given · $clinic';
    if (project.isEmpty ||
        clinic.isEmpty ||
        project.contains(' · ') ||
        fact.runes.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\ufeff]')
            .hasMatch(fact)) {
      setState(
        () => error =
            '请填写项目和机构，合计最多 ${number.length == 2 ? 41 : 42} 字，项目中请勿使用「 · 」。',
      );
      return;
    }
    if (!RegExp(r'^[1-9][0-9]?$').hasMatch(number) || dose == null) {
      setState(() => error = '请填写 1 到 99 的剂次。');
      return;
    }
    if (date == null ||
        date.year < 1900 ||
        date.toIso8601String().split('T').first != given ||
        given.compareTo(today.toIso8601String().split('T').first) > 0) {
      setState(() => error = '请核对实际日期，不能晚于今天（北京时间）。');
      return;
    }
    widget.save(
      VaccinationInput(
        ticket: widget.card.ticket,
        requestId: const Uuid().v4(),
        project: project,
        dose: dose,
        given: given,
        clinic: clinic,
      ),
    );
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('${widget.card.child} · 登记疫苗接种'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '请对照接种凭证。预约或到场不代表已接种。\n${widget.card.family} · 可见：${widget.card.viewers}',
        ),
        for (final e in ['接种项目', '第几剂', '实际接种日期（YYYY-MM-DD）', '接种机构'].indexed)
          TextFormField(
            decoration: InputDecoration(labelText: e.$2),
            onChanged: (v) => fields[e.$1] = v.trim(),
          ),
        if (error != null) Text(error!),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: submit, child: const Text('确认已接种')),
    ],
  );
}
