import 'package:material_ui/material_ui.dart';

import '../app/design.dart';

class TaskWeek extends StatelessWidget {
  const TaskWeek({
    super.key,
    required this.today,
    required this.selected,
    required this.dates,
    required this.choose,
  });
  final DateTime today;
  final DateTime? selected;
  final Set<DateTime> dates;
  final ValueChanged<DateTime?> choose;
  @override
  Widget build(BuildContext context) {
    final focus = selected ?? today;
    DateTime offset(int by) =>
        DateTime(focus.year, focus.month, focus.day + by);
    final first = offset(1 - focus.weekday);
    return Surface(
      padding: 10,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () async {
                    final date = await showDatePicker(
                      context: context,
                      initialDate: focus,
                      firstDate: DateTime(1971),
                      lastDate: DateTime(2100, 12, 31),
                    );
                    if (date != null && context.mounted) choose(date);
                  },
                  child: Text(
                    '${focus.year} 年 ${focus.month} 月',
                    style: Leaf.title.copyWith(fontSize: 16),
                  ),
                ),
              ),
              IconButton(
                tooltip: '上一周',
                onPressed: !first.isAfter(DateTime(1971, 1, 7))
                    ? null
                    : () => choose(offset(-7)),
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: '下一周',
                onPressed: offset(7).year > 2100
                    ? null
                    : () => choose(offset(7)),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          Row(
            children: [
              for (var i = 0; i < 7; i++)
                day(context, offset(1 - focus.weekday + i)),
            ],
          ),
        ],
      ),
    );
  }

  Widget day(BuildContext context, DateTime date) {
    final active = DateUtils.isSameDay(date, selected);
    final todayMark = DateUtils.isSameDay(date, today);
    final color = active
        ? Colors.white
        : todayMark
        ? Leaf.green
        : Leaf.ink;
    return Expanded(
      child: Semantics(
        selected: active,
        button: true,
        label: '${date.month}月${date.day}日',
        child: InkWell(
          onTap: date.year < 1971 || date.year > 2100
              ? null
              : () => choose(active ? null : date),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              color: active
                  ? Leaf.green
                  : todayMark
                  ? Leaf.mint
                  : null,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: [
                Text(
                  '一二三四五六日'[date.weekday - 1],
                  style: TextStyle(
                    color: active ? Colors.white : Leaf.soft,
                    fontSize: 12,
                  ),
                ),
                FittedBox(
                  child: Text(
                    '${date.day}',
                    style: TextStyle(
                      color: color,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: 3),
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dates.contains(date)
                        ? active
                              ? Colors.white
                              : Leaf.ochre
                        : Colors.transparent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class TaskComposer extends StatefulWidget {
  const TaskComposer({
    super.key,
    required this.initialDate,
    this.initialTitle,
    this.initialTime,
  });
  final String? initialTitle;
  final TimeOfDay? initialTime;
  final DateTime? initialDate;
  @override
  State<TaskComposer> createState() => _TaskComposerState();
}

class _TaskComposerState extends State<TaskComposer> {
  late DateTime? date = widget.initialDate;
  late TimeOfDay time =
      widget.initialTime ?? const TimeOfDay(hour: 18, minute: 0);
  late String title = widget.initialTitle ?? '';
  final form = GlobalKey<FormState>();
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      20,
      20,
      20,
      MediaQuery.viewInsetsOf(context).bottom + 22,
    ),
    child: SafeArea(
      child: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.initialTitle == null ? '新建待办' : '确认个人待办',
                    style: Leaf.title,
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextFormField(
              initialValue: widget.initialTitle,
              autofocus: widget.initialTitle == null,
              enableSuggestions: false,
              autocorrect: false,
              maxLength: 120,
              onChanged: (value) => title = value,
              validator: (value) =>
                  (value ?? '').trim().isEmpty ? '请填写待办内容' : null,
              decoration: const InputDecoration(
                labelText: '待办内容',
                hintText: '想做些什么？',
              ),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.calendar_today_outlined, size: 18),
                  onPressed: () async {
                    final result = await showDatePicker(
                      context: context,
                      initialDate: date ?? DateTime.now(),
                      firstDate: DateTime(1971),
                      lastDate: DateTime(2100, 12, 31),
                    );
                    if (mounted && result != null) {
                      setState(() => date = result);
                    }
                  },
                  label: Text(
                    date == null
                        ? '添加日期'
                        : date!.toIso8601String().substring(0, 10),
                  ),
                ),
                if (date != null) ...[
                  TextButton(
                    onPressed: () async {
                      final result = await showTimePicker(
                        context: context,
                        initialTime: time,
                      );
                      if (mounted && result != null) {
                        setState(() => time = result);
                      }
                    },
                    child: Text(time.format(context)),
                  ),
                  IconButton(
                    tooltip: '清除日期',
                    onPressed: () => setState(() => date = null),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              ],
            ),
            if (widget.initialTitle != null)
              const Text('仅保存在本机，家人不会收到通知。', style: Leaf.caption),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                final d = date;
                Navigator.pop(context, (
                  title: title,
                  due: d == null
                      ? 0
                      : DateTime(
                          d.year,
                          d.month,
                          d.day,
                          time.hour,
                          time.minute,
                        ).millisecondsSinceEpoch,
                ));
              },
              child: const Text('保存待办'),
            ),
          ],
        ),
      ),
    ),
  );
}
