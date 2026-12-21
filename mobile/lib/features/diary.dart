import 'todo.dart';
import 'anniversary.dart';
import 'visibility.dart';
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

String subjectKey(Map<String, dynamic> row) =>
    row['memberKey'] ?? 'text:${row["subject"]}';

String memberKey(String family, String member) => 'member:$family:$member';

List<Map<String, dynamic>> onDay(
  List<Map<String, dynamic>> rows,
  DateTime? day, [
  String? filter,
]) => rows
    .where(
      (row) =>
          row['trashedAt'] == null &&
          (filter == null || subjectKey(row) == filter) &&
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
  bool todos = false;
  bool anniversaries = false;
  String? owner, selected;
  MapEntry<String, String>? selection;
  String? get filter => selection?.key;
  final members = <String, String>{};
  final chosen = <Audience>{};
  final audienceOptions = <Audience, String>{};
  void resetScope() {
    audienceOptions.clear();
    chosen.clear();
  }

  String? get family => selected?.split(':')[1];
  Future<Map<Audience, String>> loadScope() => ref
      .read(identityProvider)
      .authenticated((api, token) => recipients(api, token, owner!, family));
  Future<void> chooseScope() async {
    setState(() {
      busy = true;
      resetScope();
      status = '正在核对接收人…';
    });
    try {
      final result = await loadScope();
      if (!active) return;
      audienceOptions.addAll(result);
      status = result.isEmpty ? '暂无已确认的接收人' : '请选择同一小家内的接收人';
    } catch (_) {
      if (active) status = '无法核对接收人，仍可仅自己保存';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> chooseMembers() async {
    setState(() {
      busy = true;
      members.clear();
      resetScope();
      status = '正在读取家庭名单…';
    });
    try {
      final homes = await ref
          .read(identityProvider)
          .authenticated((api, token) => api.myRosters(token));
      if (!active) return;
      for (final home in homes.items) {
        for (final person in home.people) {
          members[memberKey(home.familyId, person.ref)] =
              '${person.name} · ${home.name} · ${person.ref.substring(0, 8)}';
        }
      }
      status = members.isEmpty ? '暂无可选成员' : '请选择记录对象';
    } catch (_) {
      if (active) status = '名单暂不可用，仍可手填对象或回看本机记录';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Map<String, dynamic>? editing;
  final scroll = ScrollController();
  void select(Map<String, dynamic>? row) {
    setState(() {
      event = null;
      resetScope();
      editing = row;
      selected = row?['memberKey'];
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
    selection = null;
    selected = null;
    members.clear();
    resetScope();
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
      if (chosen.isNotEmpty) 'recipients': [for (final a in chosen) a.json],
      if (selected != null) 'memberKey': selected,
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
      if (chosen.isNotEmpty) {
        final current = await loadScope();
        if (!active) return;
        if (!allowed(chosen, current.keys.toSet(), family)) {
          setState(() {
            resetScope();
            status = '名单或授权有变化，尚未保存，请重新选择';
          });
          return;
        }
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
          selected = null;
          members.clear();
          resetScope();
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
    final visible = onDay(entries, day, filter);
    final options = <String, String>{
      if (selection != null) selection!.key: selection!.value,
    };
    for (final row in onDay(entries, null)) {
      options.putIfAbsent(
        subjectKey(row),
        () => row['memberKey'] == null
            ? '文字 · ${row["subject"]}'
            : row['subject'],
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('私人日记'),
        actions: [
          if (owner != null)
            TextButton(
              onPressed: () {
                scroll.jumpTo(0);
                setState(() {
                  todos = !todos;
                  anniversaries = false;
                });
              },
              child: const Text('待办'),
            ),
          if (owner != null)
            TextButton(
              onPressed: () {
                scroll.jumpTo(0);
                setState(() {
                  anniversaries = !anniversaries;
                  todos = false;
                });
              },
              child: const Text('纪念日'),
            ),
        ],
      ),
      body: ListView(
        scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
        controller: scroll,
        padding: const EdgeInsets.all(20),
        children: [
          if (owner != null) ...[
            Text('作者 · $owner'),
            const Text('仅本人可见，本机加密保存。助手不会记住正文。'),
            if (todos)
              Todos(
                repo: ref.read(identityProvider),
                key: ValueKey('todo.$owner'),
                owner: owner!,
                verify: () async {
                  final id = await ref.read(identityProvider).diaryOwner();
                  if (active && id != owner) lock();
                  return active && id != null && id == owner;
                },
              ),
            if (anniversaries)
              Anniversaries(
                key: ValueKey(owner),
                owner: owner!,
                verify: () async {
                  final id = await ref.read(identityProvider).diaryOwner();
                  if (active && id != owner) lock();
                  return active && id != null && id == owner;
                },
              ),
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
            TextButton(
              onPressed: locked
                  ? null
                  : selected == null
                  ? chooseMembers
                  : () => setState(() {
                      resetScope();
                      selected = null;
                      subject.clear();
                    }),
              child: Text(selected == null ? '选择家庭成员' : '取消成员选择'),
            ),
            if (!locked)
              for (final item in members.entries)
                ChoiceChip(
                  label: Text(item.value),
                  selected: selected == item.key,
                  onSelected: (yes) => setState(() {
                    resetScope();
                    selected = yes ? item.key : null;
                    subject.text = yes ? item.value : '';
                  }),
                ),
            TextField(
              controller: subject,
              readOnly: selected != null,
              enabled: !busy && editing == null,
              enableSuggestions: false,
              autocorrect: false,
              maxLength: selected == null ? 40 : null,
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
            if (editing == null) ...[
              Text(
                chosen.isEmpty ? '可见范围 · 仅自己' : '可见范围 · 已选 ${chosen.length} 人',
              ),
              const Text('同步未启用，仅在本机保存选择，不会发送。'),
              TextButton(
                onPressed: busy ? null : chooseScope,
                child: const Text('选择接收人'),
              ),
              if (audienceOptions.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : () => setState(resetScope),
                  child: const Text('仅自己'),
                ),
              for (final a in audienceOptions.keys)
                CheckboxListTile(
                  title: Text('接收人 · ${a.name} · ${a.id}'),
                  subtitle: Text(audienceOptions[a]!),
                  value: chosen.contains(a),
                  onChanged:
                      busy ||
                          (chosen.isNotEmpty && chosen.first.family != a.family)
                      ? null
                      : (v) => setState(() {
                          if (v == true) {
                            chosen.add(a);
                          } else {
                            chosen.remove(a);
                          }
                        }),
                ),
            ] else
              Text(scopeLabel(editing!)),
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
            if (options.isNotEmpty || filter != null)
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('全部对象'),
                    selected: filter == null,
                    onSelected: locked
                        ? null
                        : (_) => setState(() => selection = null),
                  ),
                  for (final item in options.entries)
                    ChoiceChip(
                      label: Text(item.value),
                      selected: filter == item.key,
                      onSelected: locked
                          ? null
                          : (yes) => setState(() => selection = item),
                    ),
                ],
              ),
            if (filter != null && visible.isEmpty) const Text('该对象在当前范围内没有记录'),
            if (day != null)
              Text('回看 · ${day!.toIso8601String().substring(0, 10)}'),
            if (filter == null && day != null && visible.isEmpty)
              const Text('这一天还没有记录'),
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
                    Text(scopeLabel(row)),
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
