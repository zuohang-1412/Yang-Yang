import '../api/client.g.dart';
import '../api/transport.dart';
import '../app/design.dart';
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

enum DiaryView { write, history, todos, anniversaries }

class Diary extends ConsumerStatefulWidget {
  const Diary({this.initialView = DiaryView.write, super.key});
  final DiaryView initialView;
  @override
  ConsumerState<Diary> createState() => _DiaryState();
}

class _DiaryState extends ConsumerState<Diary> {
  final body = TextEditingController(), subject = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  late DiaryView view = widget.initialView;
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
      view = DiaryView.write;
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
    final preview = syncDialog;
    if (preview != null && preview.isActive) {
      preview.navigator?.removeRoute(preview);
    }
    pendingStop = false;
    syncStatus.clear();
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
      await flushStops(id);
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

  Future<void> recover(Map<String, dynamic> row, String? reason) async {
    final id = owner;
    if (id == null || busy || !active) return;
    setState(() => busy = true);
    try {
      if (reason != null) {
        await eraseTrash(
          id,
          row['id'],
          reason,
          () async =>
              await ref.read(identityProvider).diaryOwner() == id &&
              active &&
              owner == id,
          diaryVersion: row['version'],
        );
      } else {
        await restoreDiary(
          id,
          row,
          () async =>
              await ref.read(identityProvider).diaryOwner() == id &&
              active &&
              owner == id,
        );
      }
      if (active) await load();
      if (active) {
        setState(() => status = reason == null ? '已恢复为私人日记' : '已永久清除');
      }
    } catch (_) {
      if (active) setState(() => status = '已到期或权限变化，操作未完成');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove(Map<String, dynamic> row) async {
    final id = owner;
    if (id == null || busy || !active) return;
    var days = 30;
    final ok = await confirmRemoval(
      context,
      '${row['recipients'] == null ? '' : '已同步的文字将停止共享。离线时对方仍可能查看，联网后请打开同步核对。恢复不会重新分享。'}这条私人日记将移入本机回收站，默认保留 30 天。关联草稿将清除，待备份将取消。',
      onDays: (v) => days = v,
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
        trashDays: days,
        edit: (
          id: row['id'] as String,
          version: (row['version'] ?? 0) as int,
          text: '',
          active: () => active && owner == id,
        ),
      );
      if (active) {
        setState(() {
          syncStatus.remove(row['id']);
          entries = next;
          status = '已移入本机回收站';
        });
        await flushStops(id);
      }
    } catch (_) {
      if (active) setState(() => status = '删除未完成，请重新打开核对');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool pendingStop = false;
  Future<void> flushStops(String id) async {
    if (!active) return;
    final repo = ref.read(identityProvider);
    try {
      for (final key in await pendingLife(id)) {
        if (!active) return;
        await repo.authenticated((api, t) {
          if (!active) throw StateError('session');
          return api.stopLife(StopLife(author: id, record: key), t);
        });
        await pendingLife(id, complete: key);
      }
      if (active) setState(() => pendingStop = false);
    } catch (_) {
      if (active) setState(() => pendingStop = true);
    }
  }

  String syncFailure(Object error, String fallback) =>
      error is ApiFailure && error.code == 'trusted_device_required'
      ? '请先到「个人空间 → 我的设备」开通本机同步'
      : fallback;

  String reception = "";
  Future<void> showLife() async {
    final id = owner;
    if (id == null || busy || !active) return;
    setState(() {
      busy = true;
      reception = "";
    });
    try {
      await flushStops(id);
      if (!active) return;
      final board = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.lifeBoard(t));
      if (!mounted || !active) return;
      LifeScope? selected;
      await showDialog<bool>(
        context: context,
        builder: (c) {
          syncDialog = ModalRoute.of<bool>(c);
          return AlertDialog(
            title: const Text('生活内容同步'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final scope in board.scopes) ...[
                    Text('${scope.name}（${scope.family.substring(0, 8)}）'),
                    Text(
                      '本人 ${scope.account} · 本机 ${scope.device}（${scope.session.substring(0, 8)}）',
                    ),
                    const Text(
                      '仅接收确认后本家新共享给我或由我发出的生活文字。旧分享、私人日记和附件不会带入。停止后本机不再显示本家同步文字。',
                    ),
                    TextButton(
                      onPressed: () {
                        selected = scope;
                        Navigator.pop(c, true);
                      },
                      child: Text(scope.enabled ? '停止本机接收' : '确认本机接收'),
                    ),
                    const Divider(),
                  ],
                  if (board.items.isEmpty) const Text('暂无可查看的同步文字'),
                  for (final item in board.items) ...[
                    Text('${item.incoming ? "来自" : "发给"} · ${item.peer}'),
                    Text(item.content),
                    const Divider(),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      );
      syncDialog = null;
      final scope = selected;
      if (!active || scope == null || scope.account != id) return;
      final request = LifeScope.fromJson({
        ...scope.toJson(),
        'enabled': !scope.enabled,
      });
      final result = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.changeLifeScope(request, t));
      if (active) {
        setState(
          () => reception = result.enabled ? '本机已开启接收，仅限之后的新分享' : '本机已停止接收',
        );
      }
    } catch (error) {
      if (active) {
        setState(() => reception = syncFailure(error, '无法在线核对，暂不展示同步文字'));
      }
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  ModalRoute<bool>? syncDialog;
  final syncStatus = <String, String>{};
  Future<void> syncEntry(Map<String, dynamic> row) async {
    final id = owner;
    if (!active || busy || id == null || row['author'] != id) return;
    final key = row['id'] as String;
    final repo = ref.read(identityProvider);
    setState(() => busy = true);
    try {
      final people = {
        for (final p in row['recipients'] as List)
          Audience(p['family'], p['version'], p['id'], p['name']),
      };
      final target = people.first;
      Future<String> check() async {
        final options = await repo.authenticated(
          (api, t) => recipients(api, t, id, target.family),
        );
        if (!active ||
            !allowed(
              people,
              options.keys.toSet(),
              row['memberKey']?.toString().split(':')[1],
            )) {
          throw StateError('scope');
        }
        return options[target]!;
      }

      final home = await check();
      if (!mounted || !active) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) {
          syncDialog = ModalRoute.of<bool>(c);
          return AlertDialog(
            title: const Text('开启生活内容同步'),
            content: SingleChildScrollView(
              child: Text(
                '家庭 · $home\n接收人 · ${people.map((p) => "${p.name}（${p.id}）").join("、")}\n仅同步这条文字，接收人可查看。不自动发送其他记录或备份原件。账号、档案、关系和权限按授权独立同步。\n\n${row["body"]}',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('确认同步'),
              ),
            ],
          );
        },
      );
      syncDialog = null;
      if (!active || ok != true) return;
      if (await check() != home ||
          !active ||
          await repo.diaryOwner() != id ||
          !active) {
        throw StateError('changed');
      }
      await pendingLife(id, begin: key);
      final latest = (await diaryRows(id)).singleWhere((r) => r['id'] == key);
      if (!active ||
          latest['trashedAt'] != null ||
          latest['version'] != row['version'] ||
          latest['body'] != row['body'] ||
          latest['recipients'].toString() != row['recipients'].toString()) {
        throw StateError('changed');
      }
      await repo.authenticated((api, t) {
        if (!active) throw StateError('session');
        return api.syncLife(
          LifeRequest(
            author: id,
            family: target.family,
            rosterVersion: target.version,
            record: key,
            version: row['version'] ?? 0,
            readers: [for (final p in people) LifeReader(publicId: p.id)],
            content: row['body'],
          ),
          t,
        );
      });
      if (active) syncStatus[key] = '已同步所选文字';
    } catch (error) {
      if (active) syncStatus[key] = syncFailure(error, '未能确认同步结果，请联网重新核对范围');
    } finally {
      if (active) setState(() => busy = false);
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
          if (old != null) syncStatus.remove(old['id']);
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
        title: Text(switch (view) {
          DiaryView.write => '私人日记',
          DiaryView.history => '我的时光',
          DiaryView.todos => '待办清单',
          DiaryView.anniversaries => '纪念日历',
        }),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (owner != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                child: Surface(
                  padding: 4,
                  child: Row(
                    children: [
                      for (final item in const [
                        (DiaryView.write, '写日记'),
                        (DiaryView.history, '时光'),
                        (DiaryView.todos, '待办'),
                        (DiaryView.anniversaries, '纪念日'),
                      ])
                        Expanded(
                          child: Semantics(
                            selected: view == item.$1,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                  vertical: 8,
                                ),
                                foregroundColor: view == item.$1
                                    ? Colors.white
                                    : Leaf.soft,
                                backgroundColor: view == item.$1
                                    ? Leaf.green
                                    : null,
                              ),
                              onPressed: busy
                                  ? null
                                  : () {
                                      FocusScope.of(context).unfocus();
                                      scroll.jumpTo(0);
                                      setState(() => view = item.$1);
                                    },
                              child: Text(item.$2, textAlign: TextAlign.center),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                children: [
                  if (owner != null) ...[
                    if (view == DiaryView.write ||
                        view == DiaryView.history) ...[
                      if (reception.isNotEmpty)
                        Semantics(liveRegion: true, child: Text(reception)),
                      if (pendingStop)
                        const Text('停止共享待同步，对方可能仍可查看。联网后点下方按钮重试。'),
                      TextButton(
                        onPressed: busy ? null : showLife,
                        child: const Text('联网核对同步文字'),
                      ),
                    ],
                    if (view == DiaryView.todos)
                      Todos(
                        repo: ref.read(identityProvider),
                        key: ValueKey('todo.$owner'),
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (active && id != owner) lock();
                          return active && id != null && id == owner;
                        },
                      ),
                    if (view == DiaryView.anniversaries)
                      Anniversaries(
                        key: ValueKey(owner),
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (active && id != owner) lock();
                          return active && id != null && id == owner;
                        },
                      ),
                    if (view == DiaryView.write)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.lock_outline_rounded,
                                size: 17,
                                color: Leaf.green,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text('作者 · $owner', style: Leaf.caption),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          const Text(
                            '仅本人可见，本机加密保存。助手不会记住正文。',
                            style: Leaf.caption,
                          ),
                          const SizedBox(height: 18),
                          SegmentedButton<bool>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(
                                value: false,
                                icon: Icon(Icons.edit_note_rounded),
                                label: Text('记事'),
                              ),
                              ButtonSegment(
                                value: true,
                                icon: Icon(Icons.favorite_border_rounded),
                                label: Text('约会'),
                              ),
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
                            decoration: const InputDecoration(
                              labelText: '记录对象（留空为自己）',
                            ),
                          ),
                          TextField(
                            controller: body,
                            enabled: !busy,
                            enableSuggestions: false,
                            autocorrect: false,
                            minLines: 4,
                            maxLines: 6,
                            maxLength: 500,
                            decoration: const InputDecoration(
                              labelText: '正文',
                              alignLabelWithHint: true,
                              hintText: '今天有哪些想留下的小事？',
                            ),
                          ),
                          if (editing == null) ...[
                            Text(
                              chosen.isEmpty
                                  ? '可见范围 · 仅自己'
                                  : '可见范围 · 已选 ${chosen.length} 人',
                            ),
                            const Text(
                              '同步未启用，仅在本机保存选择，不会发送。',
                              style: Leaf.caption,
                            ),
                            TextButton(
                              onPressed: busy ? null : chooseScope,
                              child: const Text('选择接收人'),
                            ),
                            if (audienceOptions.isNotEmpty)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => setState(resetScope),
                                child: const Text('仅自己'),
                              ),
                            for (final a in audienceOptions.keys)
                              CheckboxListTile(
                                title: Text('接收人 · ${a.name} · ${a.id}'),
                                subtitle: Text(audienceOptions[a]!),
                                value: chosen.contains(a),
                                onChanged:
                                    busy ||
                                        (chosen.isNotEmpty &&
                                            chosen.first.family != a.family)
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
                                    event == null
                                        ? '补记发生时间'
                                        : '发生于 ${minuteLabel(event!)}',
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
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: busy ? null : save,
                            child: Text(editing == null ? '保存到本机' : '保存修改'),
                          ),
                        ],
                      ),
                  ],
                  if (view == DiaryView.write && editing != null)
                    TextButton(
                      onPressed: busy ? null : () => select(null),
                      child: const Text('取消修改'),
                    ),
                  if (status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Semantics(liveRegion: true, child: Text(status)),
                    ),
                  if (owner != null &&
                      (view == DiaryView.write ||
                          view == DiaryView.history)) ...[
                    if (view == DiaryView.history &&
                        visible.isEmpty &&
                        filter == null &&
                        day == null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Image.asset(
                          'assets/meadow.png',
                          height: 146,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Center(child: Text('还没有日记', style: Leaf.title)),
                      TextButton(
                        onPressed: () => setState(() => view = DiaryView.write),
                        child: const Text('写下第一篇'),
                      ),
                    ],
                    const Section('回看日记'),

                    Wrap(
                      children: [
                        TextButton(
                          onPressed: locked
                              ? null
                              : () => setState(() => day = null),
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
                                  () =>
                                      day = DateUtils.dateOnly(DateTime.now()),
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
                    if (filter != null && visible.isEmpty)
                      const Text('该对象在当前范围内没有记录'),
                    if (day != null)
                      Text('回看 · ${day!.toIso8601String().substring(0, 10)}'),
                    if (filter == null && day != null && visible.isEmpty)
                      const Text('这一天还没有记录'),
                  ],
                  if (view == DiaryView.write || view == DiaryView.history)
                    for (final row in visible)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "${recordDay(row)?.toIso8601String().substring(0, 10) ?? '日期未知'} · ${row['date'] == true ? '约会' : '记事'} · ${row['subject']}",
                                style: Leaf.caption.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: Leaf.green,
                                ),
                              ),
                              if (row['occurredAt'] != null &&
                                  recordDay(row) != null)
                                Text(
                                  "发生于 ${minuteLabel(recordDay(row)!)} · 创建于 ${row['time'].toString().replaceFirst('T', ' ').split('.').first}",
                                ),
                              const SizedBox(height: 12),
                              Text(
                                row['body'] as String,
                                style: const TextStyle(
                                  fontSize: 17,
                                  height: 1.7,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(scopeLabel(row), style: Leaf.caption),
                              if ((row['recipients'] as List?)?.isNotEmpty ==
                                      true &&
                                  editing == null) ...[
                                TextButton(
                                  onPressed: busy ? null : () => syncEntry(row),
                                  child: const Text('预览生活内容同步'),
                                ),
                                if (syncStatus.containsKey(row['id']))
                                  Text(syncStatus[row['id']]!),
                              ],
                              Text(
                                "作者 ${row['author']} · ${row['backup'] == true
                                    ? '个人备份待处理'
                                    : row['recipients'] == null
                                    ? '仅本机'
                                    : '原记录留在本机'}",
                                style: Leaf.caption,
                              ),
                              if (editing == null)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        foregroundColor: Leaf.clay,
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => remove(row),
                                      child: const Text("删除记录"),
                                    ),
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
                                                    title: const Text(
                                                      '放弃未保存的新记录？',
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              c,
                                                              false,
                                                            ),
                                                        child: const Text(
                                                          '继续填写',
                                                        ),
                                                      ),
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              c,
                                                              true,
                                                            ),
                                                        child: const Text('放弃'),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                if (ok != true ||
                                                    !active ||
                                                    busy) {
                                                  return;
                                                }
                                              }
                                              select(row);
                                            },
                                      child: Text(
                                        row['draft'] == null
                                            ? '修改记录'
                                            : '核对私密草稿',
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                  if ((view == DiaryView.write || view == DiaryView.history) &&
                      entries.any((r) => r['trashedAt'] != null))
                    ExpansionTile(
                      title: const Text('本机回收站'),
                      children: [
                        for (final r in entries.where(
                          (r) => r['trashedAt'] != null,
                        ))
                          TrashTile(
                            key: ValueKey(r['id']),
                            end: DateTime.parse(r['expiresAt']),
                            title: r['body'],
                            subtitle: trashTiming(
                              r['trashedAt'],
                              r['expiresAt'],
                            ),
                            restore: '恢复',
                            expired: load,
                            onAction: busy
                                ? null
                                : (reason) => recover(r, reason),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
