import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:material_ui/material_ui.dart';

import '../app/design.dart';

String recordDateLabel(DateTime date) =>
    '${date.year}年${date.month}月${date.day}日';

class RecordDateFilter extends StatelessWidget {
  const RecordDateFilter({
    super.key,
    required this.date,
    required this.onPick,
    this.onClear,
  });

  final DateTime? date;
  final VoidCallback? onPick, onClear;

  @override
  Widget build(BuildContext context) => InputChip(
    avatar: const Icon(Icons.calendar_today_outlined, size: 16),
    label: Text(date == null ? '按日期' : '${date!.month}月${date!.day}日'),
    tooltip: '按日期',
    deleteButtonTooltipMessage: '清除日期',
    onPressed: onPick,
    onDeleted: onClear,
  );
}

Future<DateTime?> pickRecordDate(
  BuildContext context,
  DateTime date, {
  DateTime? firstDate,
  DateTime? lastDate,
  DateTime? today,
  String helpText = '选择日期',
}) {
  final first = DateUtils.dateOnly(firstDate ?? DateTime(1));
  final last = DateUtils.dateOnly(lastDate ?? DateTime(9999, 12, 31));
  final initial = DateUtils.dateOnly(date);
  return showDatePicker(
    context: context,
    initialDate: initial.isBefore(first)
        ? first
        : initial.isAfter(last)
        ? last
        : initial,
    currentDate: today,
    firstDate: first,
    lastDate: last,
    initialEntryMode: DatePickerEntryMode.calendarOnly,
    helpText: helpText,
    confirmText: '确定',
    cancelText: '取消',
  );
}

Future<TimeOfDay?> pickRecordTime(
  BuildContext context,
  TimeOfDay initial, {
  String helpText = '选择时间',
  TransitionBuilder? builder,
}) {
  if (Theme.of(context).platform != TargetPlatform.iOS) {
    return showTimePicker(
      context: context,
      initialTime: initial,
      builder: builder,
      helpText: helpText,
      confirmText: '确定',
      cancelText: '取消',
    );
  }
  FocusScope.of(context).unfocus();
  var selected = initial;
  return showModalBottomSheet<TimeOfDay>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: false,
    backgroundColor: Colors.white,
    builder: (sheet) {
      final content = SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
              child: Row(
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(sheet),
                    child: const Text('取消'),
                  ),
                  Expanded(
                    child: Text(
                      helpText,
                      textAlign: TextAlign.center,
                      style: Leaf.title.copyWith(fontSize: 17),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(sheet, selected),
                    child: const Text('确定'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SizedBox(
                height: 216,
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.time,
                  use24hFormat: true,
                  initialDateTime: DateTime(
                    2000,
                    1,
                    1,
                    initial.hour,
                    initial.minute,
                  ),
                  onDateTimeChanged: (date) =>
                      selected = TimeOfDay.fromDateTime(date),
                ),
              ),
            ),
          ],
        ),
      );
      return builder?.call(sheet, content) ?? content;
    },
  );
}

typedef TaskTiming = ({int due, bool remind});

class TaskComposer extends StatefulWidget {
  const TaskComposer({
    super.key,
    required this.initialDate,
    this.initialTitle,
    this.initialTime,
    this.clock = DateTime.now,
    this.onSave,
    this.onVoice,
    this.embedded = false,
    this.editTiming = false,
    this.editLabel,
    this.allowTiming = true,
    this.initialReminder = false,
    this.shared = false,
  });
  final String? initialTitle, editLabel;
  final bool allowTiming;
  final TimeOfDay? initialTime;
  final DateTime? initialDate;
  final DateTime Function() clock;
  final Future<void> Function(String title, TaskTiming timing)? onSave;
  final Future<String?> Function(String title)? onVoice;
  final bool embedded, editTiming, initialReminder, shared;
  @override
  State<TaskComposer> createState() => TaskComposerState();
}

class TaskComposerState extends State<TaskComposer> {
  late DateTime? date = widget.initialDate;
  late TimeOfDay time =
      widget.initialTime ?? const TimeOfDay(hour: 18, minute: 0);
  late String title = widget.initialTitle ?? '';
  late bool remind = widget.initialReminder;
  bool saving = false;
  final form = GlobalKey<FormState>();
  final _titleField = GlobalKey<FormFieldState<String>>();

  Future<void> _voice() async {
    final before = title;
    FocusScope.of(context).unfocus();
    final result = await widget.onVoice!(before);
    if (!mounted || result == null || saving || title != before) return;
    title = result;
    _titleField.currentState?.didChange(result);
  }

  bool get hasDraft =>
      title != (widget.initialTitle ?? '') ||
      !DateUtils.isSameDay(date, widget.initialDate) ||
      time != (widget.initialTime ?? const TimeOfDay(hour: 18, minute: 0)) ||
      remind != widget.initialReminder;

  DateTime? get due {
    final d = date;
    return d == null
        ? null
        : DateTime(d.year, d.month, d.day, time.hour, time.minute);
  }

  bool get canRemind =>
      widget.onSave != null &&
      Theme.of(context).platform == TargetPlatform.iOS &&
      (due?.isAfter(widget.clock()) ?? false);

  Future<void> chooseDate() async {
    FocusScope.of(context).unfocus();
    final today = widget.clock().toLocal();
    final result = await pickRecordDate(
      context,
      date ?? today,
      firstDate: DateTime(1971),
      lastDate: DateTime(2100, 12, 31),
      today: today,
      helpText: '到期日期',
    );
    if (mounted && result != null) setState(() => date = result);
  }

  Future<void> chooseTime() async {
    final result = await pickRecordTime(context, time, helpText: '到期时间');
    if (mounted && result != null) setState(() => time = result);
  }

  Future<void> save() async {
    if (saving || !form.currentState!.validate()) return;
    // Keep the precise stored instant for content-only edits.
    final initial = widget.initialDate;
    final ms =
        initial != null &&
            DateUtils.isSameDay(date, initial) &&
            time == widget.initialTime
        ? initial.millisecondsSinceEpoch
        : due?.millisecondsSinceEpoch ?? 0;
    final submit = widget.onSave;
    if (submit == null) {
      Navigator.pop(context, (title: title, due: ms));
      return;
    }
    if (remind && !canRemind) {
      setState(() {});
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => saving = true);
    try {
      await submit(title, (due: ms, remind: remind));
      if (mounted && !widget.embedded) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fields = AbsorbPointer(
      absorbing: saving,
      child: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.embedded)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.editTiming
                          ? '设定到期时间'
                          : widget.initialTitle == null
                          ? '新建待办'
                          : '确认个人待办',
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
            if (!widget.embedded) const SizedBox(height: 14),
            if (widget.editTiming) ...[
              Text(title, style: Leaf.title.copyWith(fontSize: 17)),
              if (widget.shared)
                const Text('对方也会看到修改后的时间', style: Leaf.caption),
              const SizedBox(height: 14),
            ] else
              TextFormField(
                key: _titleField,
                initialValue: widget.initialTitle,
                autofocus: widget.initialTitle == null,
                enableSuggestions: false,
                autocorrect: false,
                maxLength: 120,
                onChanged: (value) => title = value,
                validator: (value) =>
                    (value ?? '').trim().isEmpty ? '请填写待办内容' : null,
                decoration: InputDecoration(
                  labelText: '待办内容',
                  hintText: '想做些什么？',
                  suffixIcon: widget.onVoice == null
                      ? null
                      : TextButton.icon(
                          onPressed: saving ? null : _voice,
                          icon: const Icon(Icons.mic_none_rounded, size: 19),
                          label: const Text('语音输入'),
                        ),
                ),
              ),
            if (widget.allowTiming)
              Surface(
                padding: 0,
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(
                        Icons.calendar_today_outlined,
                        size: 21,
                      ),
                      title: Text(
                        date == null ? '添加日期' : recordDateLabel(date!),
                      ),
                      onTap: chooseDate,
                      trailing: date == null
                          ? const Icon(Icons.chevron_right_rounded)
                          : IconButton(
                              tooltip: '清除日期',
                              onPressed: () => setState(() {
                                date = null;
                                remind = false;
                              }),
                              icon: const Icon(Icons.close_rounded, size: 18),
                            ),
                    ),
                    if (date != null) ...[
                      const Divider(height: 1, indent: 50),
                      ListTile(
                        leading: const Icon(Icons.schedule_rounded, size: 22),
                        title: const Text('到期时间'),
                        onTap: chooseTime,
                        trailing: Text(
                          '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
                          style: Leaf.title.copyWith(
                            fontSize: 17,
                            color: Leaf.green,
                          ),
                        ),
                      ),
                    ],
                    if (canRemind || remind) ...[
                      const Divider(height: 1, indent: 50),
                      SwitchListTile.adaptive(
                        secondary: const Icon(Icons.notifications_none_rounded),
                        title: const Text('到时提醒我'),
                        subtitle: canRemind
                            ? const Text('只在这台设备提醒，通知隐藏内容', style: Leaf.caption)
                            : const Text(
                                '请选择未来的时间，或关闭提醒后保存',
                                style: TextStyle(color: Leaf.clay),
                              ),
                        value: remind,
                        onChanged: (v) => setState(() => remind = v),
                      ),
                    ],
                  ],
                ),
              ),
            if (widget.initialTitle != null &&
                !widget.editTiming &&
                widget.editLabel == null)
              const Text('这是个人待办，家人不会收到通知。', style: Leaf.caption),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: saving ? null : save,
              child: Text(
                saving
                    ? (remind ? '正在保存并安排提醒…' : '正在保存…')
                    : widget.editTiming
                    ? date == null
                          ? '清除到期时间'
                          : '保存到期时间'
                    : widget.editLabel ?? '保存待办',
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.embedded) return fields;
    return PopScope(
      canPop: !saving,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          8,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 22,
        ),
        child: SafeArea(child: fields),
      ),
    );
  }
}
