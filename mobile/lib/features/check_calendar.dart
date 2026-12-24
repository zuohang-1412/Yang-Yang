import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class CheckDates extends StatefulWidget {
  const CheckDates(
    this.repo,
    this.owner,
    this.revision, {
    required super.key,
    required this.history,
    required this.enabled,
  });
  final IdentityRepository repo;
  final String owner;
  final int revision;
  final bool history, enabled;
  @override
  State<CheckDates> createState() => _CheckDatesState();
}

class _CheckDatesState extends State<CheckDates> {
  CheckCalendar? data;
  final input = TextEditingController();
  String? editing, error;
  bool open = false, busy = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    if (!widget.history) {
      load();
      timer = Timer.periodic(
        const Duration(minutes: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> load({List<String>? times, bool? remind}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.repo.checks(
        widget.owner,
        widget.revision,
        active: () => mounted,
        history: widget.history,
        expected: data?.version,
        replace: times,
        remind: remind,
      );
      if (!mounted) return;
      data = result;
      if (times != null) {
        editing = null;
        input.clear();
      }
    } catch (_) {
      data = null;
      editing = null;
      input.clear();
      error = '请重新读取检查日并核对';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void save() {
    final time = input.text.trim();
    final date = checkMinute(time);
    final list = [...data!.times]..remove(editing);
    if (date == null ||
        !date.isAfter(DateTime.now()) ||
        list.contains(time) ||
        list.length >= 100) {
      setState(() => error = '填写未来的本地检查时间，不能重复，最多 100 条');
      return;
    }
    load(times: list..add(time));
  }

  Widget button(String text, VoidCallback action) => TextButton(
    onPressed: busy || !widget.enabled ? null : action,
    child: Text(text),
  );
  @override
  Widget build(BuildContext context) {
    final value = data;
    return Column(
      children: [
        if (!widget.history &&
            value != null &&
            value.remind &&
            checkTomorrow(value.times, DateTime.now()))
          const Text('明天有检查，请核对个人日历'),
        button(
          open
              ? '收起检查日'
              : widget.history
              ? '只读查看检查日'
              : '个人日历 · 检查日',
          () {
            setState(() => open = !open);
            if (open) load();
          },
        ),
        if (error != null) Text(error!),
        if (open && value != null) ...[
          for (final time in value.times)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('检查 · $time'),
                if (!widget.history)
                  button(
                    '改时间',
                    () => setState(() {
                      editing = time;
                      input.text = time;
                    }),
                  ),
              ],
            ),
          if (value.times.isEmpty) const Text('尚未记录检查日'),
          if (!widget.history) ...[
            const Text('只记本地时间。改期不会修改已发邀请，请另行核对。可在待办的陪同任务中点选时间。'),
            TextField(
              key: const ValueKey('checkTime'),
              controller: input,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: '检查时间 YYYY-MM-DD HH:mm',
              ),
            ),
            button(editing == null ? '保存检查日' : '保存改期', save),
            if (editing != null)
              button(
                '放弃改期',
                () => setState(() {
                  editing = null;
                  input.clear();
                }),
              ),
            if (value.times.isNotEmpty)
              button(
                value.remind ? '关闭检查前一天提醒' : '开启检查前一天提醒（仅在个人工具内）',
                () => load(remind: !value.remind),
              ),
          ],
        ],
      ],
    );
  }
}
