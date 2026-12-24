import 'package:material_ui/material_ui.dart';

import 'health_log.dart';
import 'identity/data/identity_repository.dart';

class HealthCalendar extends StatefulWidget {
  const HealthCalendar(
    this.repo,
    this.owner,
    this.revision, {
    required this.enabled,
    required this.active,
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final bool enabled;
  final bool Function() active;
  @override
  State<HealthCalendar> createState() => _HealthCalendarState();
}

class _HealthCalendarState extends State<HealthCalendar> {
  final fields = List.generate(4, (_) => TextEditingController());
  HealthLog? log;
  bool busy = false, editing = false;
  String? month;
  String? original, removing, error;
  @override
  void dispose() {
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }

  void reset() {
    for (final field in fields) {
      field.clear();
    }
    editing = false;
    original = null;
    removing = null;
    error = null;
  }

  void edit([String? day]) => setState(() {
    reset();
    editing = true;
    original = day;
    if (day != null) {
      fields.first.text = day;
      for (var i = 0; i < 3; i++) {
        fields[i + 1].text = log!.days[day]![i];
      }
    }
  });
  Future<void> apply() async {
    if (busy || !widget.active()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final next = await widget.repo.healthLog(
        widget.owner,
        widget.revision,
        active: () => mounted && widget.active(),
        expected: log?.version,
        original: original ?? removing,
        date: editing ? fields.first.text.trim() : null,
        notes: editing
            ? fields.skip(1).map((c) => c.text.trim()).toList()
            : null,
      );
      if (mounted) {
        if (editing) month = fields.first.text.trim().substring(0, 7);
        reset();
        log = next;
      }
    } on HealthInputError catch (e) {
      if (mounted) error = editing ? e.message : '无法读取，请核对本机记录';
    } catch (_) {
      if (mounted) {
        reset();
        log = null;
        error = '无法确认记录，请重新打开核对';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !busy && widget.enabled;
    final dates = (log?.days.keys.toList() ?? <String>[])..sort();
    final months = dates.reversed
        .map((d) => d.substring(0, 7))
        .toSet()
        .toList();
    final selected = months.contains(month) ? month : months.firstOrNull;
    const labels = ['日期 YYYY-MM-DD', '围绝经期感受', '睡眠', '就诊问题'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (log == null)
          OutlinedButton(
            onPressed: enabled ? apply : null,
            child: const Text('长期个人健康日历'),
          )
        else ...[
          TextButton(
            onPressed: enabled
                ? () => setState(() {
                    reset();
                    log = null;
                  })
                : null,
            child: const Text('收起长期日历'),
          ),
          const Text('本人手记 · 每天一条，可只记睡眠或问题。仅本机加密保存，不同步、不备份，不推断阶段或提供诊疗建议。'),
          if (editing) ...[
            for (var i = 0; i < 4; i++)
              TextField(
                key: ValueKey('health$i'),
                controller: fields[i],
                enabled: enabled,
                enableSuggestions: false,
                autocorrect: false,
                maxLines: i == 0 ? 1 : 3,
                decoration: InputDecoration(labelText: labels[i]),
              ),
            FilledButton(
              onPressed: enabled ? apply : null,
              child: const Text('保存当天记录'),
            ),
            TextButton(
              onPressed: enabled ? () => setState(reset) : null,
              child: const Text('放弃编辑'),
            ),
          ] else ...[
            OutlinedButton(
              onPressed: enabled ? () => edit() : null,
              child: const Text('新增一天'),
            ),
            if (log!.days.isEmpty) const Text('还没有个人健康记录'),
            if (months.isNotEmpty)
              SizedBox(
                height: 56,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: months.length,
                  itemBuilder: (context, index) {
                    final m = months[index];
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(m),
                        selected: selected == m,
                        onSelected: enabled
                            ? (_) => setState(() {
                                month = m;
                                removing = null;
                              })
                            : null,
                      ),
                    );
                  },
                ),
              ),
            for (final day in dates.reversed.where(
              (day) => day.startsWith(selected!),
            ))
              ExpansionTile(
                key: ValueKey(day),
                title: Text(day),
                onExpansionChanged: (_) => setState(() => removing = null),
                children: [
                  for (var i = 0; i < 3; i++)
                    if (log!.days[day]![i].isNotEmpty)
                      ListTile(
                        title: Text(labels[i + 1]),
                        subtitle: Text(log!.days[day]![i]),
                      ),
                  if (removing == day) ...[
                    Text('删除 $day 的全部手记？删除后无法恢复。'),
                    TextButton(
                      onPressed: enabled ? apply : null,
                      child: const Text('确认删除当天记录'),
                    ),
                    TextButton(
                      onPressed: enabled ? () => setState(reset) : null,
                      child: const Text('保留记录'),
                    ),
                  ] else ...[
                    TextButton(
                      onPressed: enabled ? () => edit(day) : null,
                      child: const Text('更正当天记录'),
                    ),
                    TextButton(
                      onPressed: enabled
                          ? () => setState(() => removing = day)
                          : null,
                      child: const Text('删除当天记录'),
                    ),
                  ],
                ],
              ),
          ],
        ],
        if (error != null) Text(error!),
      ],
    );
  }
}
