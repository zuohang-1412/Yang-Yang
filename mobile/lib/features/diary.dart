import 'delete_dialog.dart';
import 'diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

DateTime? recordDay(Map<String, dynamic> row) =>
    DateTime.tryParse((row['occurredAt'] ?? row['time']).toString())?.toLocal();

String minuteLabel(DateTime value) =>
    value.toIso8601String().substring(0, 16).replaceFirst('T', ' ');

DateTime? parseEvent(String input, DateTime now) {
  final value = DateTime.tryParse(input);
  if (value == null ||
      value.year < 1 ||
      minuteLabel(value) != input ||
      value.isAfter(now)) {
    return null;
  }
  return value;
}

List<Map<String, dynamic>> onDay(
  List<Map<String, dynamic>> rows,
  DateTime? day,
) => rows
    .where(
      (row) =>
          row['trashedAt'] == null &&
          (day == null || DateUtils.isSameDay(recordDay(row), day)),
    )
    .toList();

class Diary extends ConsumerStatefulWidget {
  const Diary({super.key});
  @override
  ConsumerState<Diary> createState() => _DiaryState();
}

class _DiaryState extends ConsumerState<Diary> {
  final body = TextEditingController(), subject = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  String? owner;
  Map<String, dynamic>? editing;
  final scroll = ScrollController();
  void select(Map<String, dynamic>? row) {
    setState(() {
      event = null;
      editing = row;
      body.text = row?['draft'] ?? row?['body'] ?? '';
      subject.text = row?['subject'] ?? '';
      date = row?['date'] ?? false;
      backup = row?['backup'] ?? false;
      status = row?['draft'] == null ? '' : '已恢复旧版草稿，请核对下方最新正文';
    });
    scroll.jumpTo(0);
  }

  String status = '正在打开…';
  bool date = false, backup = false, busy = false;
  List<Map<String, dynamic>> entries = [];
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(lock);
    load();
  }

  DateTime? day;
  DateTime? event;
  ModalRoute<DateTime>? eventDialog;
  Future<void> pickEvent() async {
    var input = minuteLabel(event ?? DateTime.now());
    String? error;
    final result = await showDialog<DateTime>(
      context: context,
      builder: (c) {
        eventDialog = ModalRoute.of<DateTime>(c);
        return StatefulBuilder(
          builder: (c, refresh) => AlertDialog(
            title: const Text('补记发生时间'),
            scrollable: true,
            content: TextFormField(
              initialValue: input,
              autofocus: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: '本地时间（24 小时制）',
                helperText: '年-月-日 时:分',
                errorText: error,
              ),
              onChanged: (v) => input = v.trim(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  final value = parseEvent(input, DateTime.now());
                  if (value == null) {
                    refresh(() => error = '请填写有效时间，且不晚于现在');
                    return;
                  }
                  Navigator.pop(c, value);
                },
                child: const Text('确定'),
              ),
            ],
          ),
        );
      },
    );
    eventDialog = null;
    if (active && result != null) setState(() => event = result);
  }

  Future<void> pickDay() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: day ?? now,
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      confirmText: '确定',
      cancelText: '取消',
      helpText: '选择回看日期',
    );
    if (mounted && owner != null && picked != null) {
      setState(() => day = picked);
    }
  }

  void lock() {
    final dialog = eventDialog;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
    day = null;
    body.clear();
    subject.clear();
    event = null;
    setState(() {
      owner = null;
      editing = null;
      entries = [];
      status = '账号已变化，请重新打开';
    });
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lock);
    scroll.dispose();
    body.dispose();
    subject.dispose();
    super.dispose();
  }

  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  Future<void> load() async {
    try {
      final id = await ref.read(identityProvider).diaryOwner();
      if (id == null) {
        if (active) setState(() => status = '请先联网登录或进入账号核验身份');
        return;
      }
      final rows = await diaryRows(id, includeTrash: true);
      if (active) {
        setState(() {
          owner = id;
          entries = rows;
          status = '';
        });
      }
    } catch (_) {
      if (active) setState(() => status = '无法打开日记，请稍后重试');
    }
  }

  Future<void> remove(Map<String, dynamic> row) async {
    final id = owner;
    if (id == null || busy || !active) return;
    final ok = await confirmRemoval(
      context,
      '这条私人日记将移入本机回收站，默认保留 30 天。关联草稿将清除，待备份将取消。',
    );
    if (ok != true || !active || busy) return;
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !active) {
        if (active) lock();
        return;
      }
      final next = await diaryRows(
        id,
        includeTrash: true,
        trash: true,
        edit: (
          id: row['id'] as String,
          version: (row['version'] ?? 0) as int,
          text: '',
          active: () => active && owner == id,
        ),
      );
      if (active) {
        setState(() {
          entries = next;
          status = '已移入本机回收站';
        });
      }
    } catch (_) {
      if (active) setState(() => status = '删除未完成，请重新打开核对');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    final id = owner;
    if (id == null || busy) return;
    if (body.text.trim().isEmpty) {
      setState(() => status = '写点内容再保存');
      return;
    }
    final entry = <String, dynamic>{
      'author': id,
      'subject': subject.text.trim().isEmpty ? '自己' : subject.text.trim(),
      'date': date,
      'body': body.text.trim(),
      'backup': backup,
      if (event != null) 'occurredAt': event!.toIso8601String(),
      'time': DateTime.now().toIso8601String(),
    };
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !active) {
        if (active) lock();
        return;
      }
      final old = editing;
      final next = await diaryRows(
        id,
        includeTrash: true,
        append: old == null ? entry : null,
        edit: old == null
            ? null
            : (
                id: old['id'] as String,
                version: (old['version'] ?? 0) as int,
                text: entry['body'] as String,
                active: () => active && owner == id,
              ),
      );
      if (active) {
        setState(() {
          entries = next;
          if (event != null) day = DateUtils.dateOnly(event!);
          editing = null;
          body.clear();
          subject.clear();
          event = null;
          date = false;
          backup = false;
          status =
              old != null &&
                  next.any((r) => r['id'] == old['id'] && r['draft'] != null)
              ? '记录已更新，改动另存为本机私密草稿'
              : '已加密保存在本机';
        });
      }
    } catch (_) {
      if (active) setState(() => status = '保存失败，请重试');
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = busy || editing != null;
    final visible = onDay(entries, day);
    return Scaffold(
      appBar: AppBar(title: const Text('私人日记')),
      body: ListView(
        controller: scroll,
        padding: const EdgeInsets.all(20),
        children: [
          if (owner != null) ...[
            Text('作者 · $owner'),
            const Text('仅本人可见，本机加密保存。助手不会记住正文。'),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('记事')),
                ButtonSegment(value: true, label: Text('约会')),
              ],
              selected: {date},
              onSelectionChanged: editing != null || busy
                  ? null
                  : (s) => setState(() => date = s.single),
            ),
            TextField(
              controller: subject,
              enabled: !busy && editing == null,
              enableSuggestions: false,
              autocorrect: false,
              maxLength: 40,
              decoration: const InputDecoration(labelText: '记录对象（留空为自己）'),
            ),
            TextField(
              controller: body,
              enabled: !busy,
              enableSuggestions: false,
              autocorrect: false,
              minLines: 3,
              maxLines: 6,
              maxLength: 500,
              decoration: const InputDecoration(labelText: '正文'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('本篇加入个人备份'),
              subtitle: const Text('仅记录选择，尚未上传。卸载前请留意数据丢失风险。'),
              value: backup,
              onChanged: editing != null || busy
                  ? null
                  : (v) => setState(() => backup = v!),
            ),
            if (editing == null)
              Wrap(
                children: [
                  TextButton(
                    onPressed: busy ? null : pickEvent,
                    child: Text(
                      event == null ? '补记发生时间' : '发生于 ${minuteLabel(event!)}',
                    ),
                  ),
                  if (event != null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() => event = null),
                      child: const Text('取消补记'),
                    ),
                ],
              ),
            FilledButton(
              onPressed: busy ? null : save,
              child: Text(editing == null ? '保存到本机' : '保存修改'),
            ),
          ],
          if (editing != null)
            TextButton(
              onPressed: busy ? null : () => select(null),
              child: const Text('取消修改'),
            ),
          Text(status),
          if (owner != null) ...[
            Wrap(
              children: [
                TextButton(
                  onPressed: locked ? null : () => setState(() => day = null),
                  child: const Text('全部'),
                ),
                TextButton(
                  onPressed: locked
                      ? null
                      : () {
                          final now = DateTime.now();
                          setState(
                            () => day = DateTime(
                              now.year,
                              now.month,
                              now.day - 1,
                            ),
                          );
                        },
                  child: const Text('昨天'),
                ),
                TextButton(
                  onPressed: locked
                      ? null
                      : () => setState(
                          () => day = DateUtils.dateOnly(DateTime.now()),
                        ),
                  child: const Text('今天'),
                ),
                TextButton(
                  onPressed: locked ? null : pickDay,
                  child: const Text('具体日期'),
                ),
              ],
            ),
            if (day != null)
              Text('回看 · ${day!.toIso8601String().substring(0, 10)}'),
            if (day != null && visible.isEmpty) const Text('这一天还没有记录'),
          ],
          for (final row in visible)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "${recordDay(row)?.toIso8601String().substring(0, 10) ?? '日期未知'} · ${row['date'] == true ? '约会' : '记事'} · ${row['subject']}",
                    ),
                    if (row['occurredAt'] != null && recordDay(row) != null)
                      Text(
                        "发生于 ${minuteLabel(recordDay(row)!)} · 创建于 ${row['time'].toString().replaceFirst('T', ' ').split('.').first}",
                      ),
                    Text(row['body'] as String),
                    if (editing == null)
                      TextButton(
                        onPressed: busy ? null : () => remove(row),
                        child: const Text("删除记录"),
                      ),
                    if (editing == null)
                      TextButton(
                        key: ValueKey(row['id']),
                        onPressed: busy
                            ? null
                            : () async {
                                if (body.text.isNotEmpty ||
                                    event != null ||
                                    subject.text.isNotEmpty ||
                                    date ||
                                    backup) {
                                  final ok = await showDialog<bool>(
                                    context: context,
                                    builder: (c) => AlertDialog(
                                      title: const Text('放弃未保存的新记录？'),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(c, false),
                                          child: const Text('继续填写'),
                                        ),
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(c, true),
                                          child: const Text('放弃'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (ok != true || !active || busy) return;
                                }
                                select(row);
                              },
                        child: Text(row['draft'] == null ? '修改记录' : '核对私密草稿'),
                      ),
                    Text(
                      "作者 ${row['author']} · ${row['backup'] == true ? '个人备份待处理' : '仅本机'}",
                    ),
                  ],
                ),
              ),
            ),
          if (entries.any((r) => r['trashedAt'] != null))
            ExpansionTile(
              title: const Text('本机回收站'),
              children: [
                for (final r in entries.where((r) => r['trashedAt'] != null))
                  ListTile(
                    title: Text(r['body']),
                    subtitle: Text(trashTiming(r['trashedAt'], r['expiresAt'])),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
