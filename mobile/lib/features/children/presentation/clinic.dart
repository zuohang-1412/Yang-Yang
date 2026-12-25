import 'dart:async';

import 'package:material_ui/material_ui.dart';

String clinicStatus(String day, DateTime now) {
  final today = now.toIso8601String().split('T').first;
  if (day == today) return '今天门诊';
  return day.compareTo(today) < 0 ? '待核对' : '下次门诊';
}

class ClinicReminder extends StatefulWidget {
  const ClinicReminder(this.day, {super.key});
  final String day;
  @override
  State<ClinicReminder> createState() => _ClinicReminderState();
}

class _ClinicReminderState extends State<ClinicReminder> {
  Timer? timer;
  @override
  void initState() {
    super.initState();
    schedule();
  }

  void schedule() {
    final now = DateTime.now();
    timer = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        setState(() {});
        schedule();
      },
    );
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Text('门诊约定 ${widget.day} · ${clinicStatus(widget.day, DateTime.now())}');
}

class ClinicDialog extends StatefulWidget {
  const ClinicDialog(this.child, this.day, this.cancel, this.save, {super.key});
  final String child, day;
  final bool cancel;
  final ValueChanged<String> save;
  @override
  State<ClinicDialog> createState() => _ClinicDialogState();
}

class _ClinicDialogState extends State<ClinicDialog> {
  final form = GlobalKey<FormState>();
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('${widget.child} · ${widget.cancel ? "取消提醒" : "门诊约定"}'),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.day.isNotEmpty) Text('原约定 ${widget.day}'),
          Text(
            widget.cancel
                ? '仅移除应用内提醒，门诊预约和接种记录不变。'
                : '请照门诊给出的日期填写。仅在这里提醒，不代表已预约、到场或接种。',
          ),
          if (!widget.cancel)
            TextFormField(
              initialValue: widget.day,
              decoration: const InputDecoration(
                labelText: '门诊日期',
                hintText: 'YYYY-MM-DD',
              ),
              validator: (value) {
                final day = value?.trim() ?? '';
                final date = DateTime.tryParse(day);
                if (day.length != 10 ||
                    date == null ||
                    date.year < 1900 ||
                    date.toIso8601String().split('T').first != day) {
                  return '请按年-月-日填写有效日期';
                }
                if (day == widget.day) return '请选择新的日期';
                return null;
              },
              onSaved: (v) => widget.save(v!.trim()),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('返回'),
      ),
      FilledButton(
        onPressed: () {
          if (!form.currentState!.validate()) return;
          form.currentState!.save();
          Navigator.pop(context, true);
        },
        child: Text(widget.cancel ? '确认取消提醒' : '保存提醒'),
      ),
    ],
  );
}
