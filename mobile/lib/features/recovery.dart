import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'todo.dart' show parseDue, dueText;

class Recovery extends StatefulWidget {
  const Recovery(
    this.owner,
    this.repo,
    this.revision,
    this.active, {
    super.key,
  });
  final String owner;
  final IdentityRepository repo;
  final int revision;
  final bool Function() active;
  @override
  State<Recovery> createState() => _RecoveryState();
}

class _RecoveryState extends State<Recovery> {
  final time = TextEditingController(),
      feeling = TextEditingController(),
      shiftTime = TextEditingController();
  final scope = IdentityRepository.receiptScope.value;
  String kind = '休息', epoch = '', message = '', task = shiftTasks.first;
  bool busy = false, remind = false, shiftMessage = false;
  List<RecoveryNote> rows = [];
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
    run();
  }

  @override
  void dispose() {
    timer.cancel();
    time.dispose();
    feeling.dispose();
    shiftTime.dispose();
    super.dispose();
  }

  bool get active =>
      mounted &&
      widget.active() &&
      scope == IdentityRepository.receiptScope.value &&
      widget.revision == IdentityRepository.sessionRevision.value;
  Future<String> current() =>
      widget.repo.recoveryEpoch(widget.owner, widget.revision);
  Future<bool> verify() async => active && await current() == epoch && active;

  Future<void> run({
    bool save = false,
    RecoveryNote? toggle,
    bool shift = false,
  }) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
      shiftMessage = shift;
    });
    try {
      if (epoch.isEmpty) epoch = await current();
      if (!active) return;
      final at = parseDue(time.text.trim()),
          due = parseDue(shiftTime.text.trim());
      if ((save && at == null) || (shift && due == null)) {
        message = '请填写有效的本地时间，如 2027-01-06 09:30';
        return;
      }
      if (save && kind == '心情' && feeling.text.trim().isEmpty) {
        message = '请先写下这次的心情';
        return;
      }
      rows = await recoveryNotes(
        widget.owner,
        verify,
        add: save
            ? (
                kind: kind,
                at: at!,
                feeling: feeling.text.trim(),
                epoch: kind != '心情' && remind ? epoch : '',
              )
            : null,
        toggle: toggle,
        nextEpoch: toggle?.epoch == epoch ? '' : epoch,
        shift: shift ? task : null,
        due: due,
      );
      if (!active) return;
      if (save) {
        time.clear();
        feeling.clear();
        remind = false;
      }
      if (shift) {
        shiftTime.clear();
        message = '已加入本人待办。请在待办开启本次指派同步，选择指派负责人，核对后发送。删除该待办可撤回请求。';
      }
    } catch (_) {
      message = '未能保存或读取，请检查是否重复，或重新打开个人工具';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(String label, TextEditingController c, int limit) => TextField(
    key: ValueKey(label),
    controller: c,
    enabled: !busy,
    maxLength: limit,
    enableSuggestions: false,
    autocorrect: false,
    enableIMEPersonalizedLearning: false,
    decoration: InputDecoration(labelText: label),
  );
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('恢复日历 · 仅本人本机。提醒只在此处显示，切换或暂停后需重新开启。原有训练记录仍在日计划，不生成训练或作诊疗判断。'),
      const Text('本地时间格式 YYYY-MM-DD HH:mm'),
      Wrap(
        children: [
          for (final k in ['休息', '随访', '心情'])
            ChoiceChip(
              label: Text(k),
              selected: kind == k,
              onSelected: busy ? null : (_) => setState(() => kind = k),
            ),
        ],
      ),
      field('恢复日期和时间', time, 16),
      field(kind == '心情' ? '情绪感受' : '情绪感受（选填）', feeling, 400),
      if (kind != '心情')
        CheckboxListTile(
          value: remind,
          onChanged: busy ? null : (v) => setState(() => remind = v!),
          title: const Text('启用这次日历提醒'),
        ),
      FilledButton(
        onPressed: busy ? null : () => run(save: true),
        child: const Text('加入恢复日历'),
      ),
      if (message.isNotEmpty && !shiftMessage) Text(message),
      for (final r in rows)
        ListTile(
          title: Text(
            '${dueText(DateTime.fromMillisecondsSinceEpoch(r.at))} · ${r.kind}',
          ),
          subtitle: Text(
            '${r.feeling}\n${r.epoch != epoch
                ? "提醒已关"
                : r.at <= DateTime.now().millisecondsSinceEpoch
                ? "已到时间"
                : "待提醒"}',
          ),
          trailing: r.kind == '心情'
              ? null
              : Switch(
                  value: r.epoch == epoch,
                  onChanged: busy ? null : (_) => run(toggle: r),
                ),
        ),
      const Text('单次代班 · 单独填写任务时间。暂停日历不会撤回已发请求。'),
      Wrap(
        children: [
          for (final k in shiftTasks)
            ChoiceChip(
              label: Text(k),
              selected: k == task,
              onSelected: busy ? null : (_) => setState(() => task = k),
            ),
        ],
      ),
      field('代班日期和时间', shiftTime, 16),
      OutlinedButton(
        onPressed: busy ? null : () => run(shift: true),
        child: const Text('仅将所选代班加入本人待办'),
      ),
      if (message.isNotEmpty && shiftMessage) Text(message),
    ],
  );
}
