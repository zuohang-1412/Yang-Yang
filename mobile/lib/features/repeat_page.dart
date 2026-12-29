import 'dart:async';

import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'recurring.dart';
import 'reminders.dart' show vault;

String _key(String owner) => 'repeat.v1.$owner';
String _ref(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();
String choreSource(ChoreCard c) => _ref(['chore', c.toJson()]);
String eventSource(CalendarHome h, VisibleAppointment e) =>
    // Keep the v0.19.8 field order and exclude discussion-only changes.
    _ref([
      h.selfRef,
      e.toJson()
        ..remove('steps')
        ..remove('tag')
        ..remove('stage')
        ..remove('priority')
        ..remove('thread')
        ..remove('notice'),
    ]);
Map<String, RepeatPlan> _decode(String? raw) =>
    (jsonDecode(raw ?? '{}') as Map<String, dynamic>).map(
      (k, v) => MapEntry(k, RepeatPlan.read(v)),
    );

Future<Map<String, String>> _sources(
  IdentityRepository repo,
  String owner,
  Calendars calendars,
) async {
  final sources = {'': '本人'};
  for (final home in calendars.items) {
    for (final e in home.events.where((e) => e.owner == home.selfRef)) {
      sources[eventSource(home, e)] = '日程 · ${e.title}';
    }
  }
  try {
    final board = await repo.authenticatedOwner(
      owner,
      (api, t) => api.allowanceBoard(t),
    );
    for (final c in board.tasks.where((c) => c.state == 'accept')) {
      sources[choreSource(c)] = '家务 · ${c.title}';
    }
  } catch (_) {
    /* Fail closed for chores while keeping independent plans usable. */
  }
  return sources;
}

Future<List<String>> repeatSignals(
  IdentityRepository repo,
  String owner,
) async {
  final raw = await vault.read(key: _key(owner));
  if (raw == null) return [];
  final plans = _decode(raw);
  final due = plans.values
      .where((p) => p.due(DateTime.now()).isNotEmpty)
      .toList();
  if (due.isEmpty) return [];
  final calendars = await repo.authenticatedOwner(
    owner,
    (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
  );
  final sources = await _sources(repo, owner, calendars);
  if (await repo.diaryOwner() != owner ||
      await vault.read(key: _key(owner)) != raw) {
    return [];
  }
  return due
      .where((p) => sources.containsKey(p.source))
      .expand((p) => p.due(DateTime.now()))
      .toSet()
      .toList();
}

String _stamp(DateTime d) => d.toString().substring(0, 16);
DateTime? parseWall(String s, {int lastYear = 2088}) {
  final d = DateTime.tryParse('${s.trim()}Z');
  return d != null &&
          d.year >= 1901 &&
          d.year <= lastYear &&
          _stamp(d) == s.trim()
      ? d
      : null;
}

class RepeatPage extends StatefulWidget {
  const RepeatPage(this.repo, {super.key, this.source = '', this.start});
  final IdentityRepository repo;
  final String source;
  final DateTime? start;
  @override
  State<RepeatPage> createState() => _RepeatPageState();
}

class _RepeatPageState extends State<RepeatPage> with WidgetsBindingObserver {
  Timer? poll;
  int epoch = 0;
  bool front = true;
  String? editingSource;
  void dismissEditor() {
    if (editingSource != null &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == false) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    front = state == AppLifecycleState.resumed;
    if (!front) {
      epoch++;
      dismissEditor();
      setState(() {
        sources = {};
      });
    } else if (!busy) {
      refresh();
    }
  }

  Set<DateTime> overlaps([String? except]) => reminderSlots(
    _decode(raw).entries
        .where((e) => e.key != except && sources.containsKey(e.value.source))
        .map((e) => e.value),
  );

  final session = IdentityRepository.sessionRevision.value;
  final title = TextEditingController(), date = TextEditingController();
  String draftId = const Uuid().v4();
  String mode = '每周',
      zone = 'Asia/Shanghai',
      error = '',
      owner = '',
      source = '';
  bool alert = false, busy = false;
  String? raw;
  Map<String, String> sources = {};
  RepeatPlan? preview;
  bool get current =>
      mounted && IdentityRepository.sessionRevision.value == session;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (front && !busy && current && sources.isNotEmpty) {
        refresh();
      }
    });
    source = widget.source;
    date.text = _stamp(
      ((widget.start ?? DateTime.now().add(const Duration(days: 1))).toUtc())
          .add(const Duration(hours: 8)),
    );
    IdentityRepository.sessionRevision.addListener(close);
    refresh();
  }

  void close() {
    if (mounted) {
      setState(() {
        sources = {};
        raw = null;
        preview = null;
      });
      Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(close);
    poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    title.dispose();
    date.dispose();
    super.dispose();
  }

  Future<void> refresh({Map<String, RepeatPlan>? next, String? check}) async {
    if (!current || busy || !front) return;
    final ticket = epoch;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      final id = await widget.repo.diaryOwner();
      if (id == null || !current || owner != '' && owner != id) {
        throw StateError('session');
      }
      final calendars = await widget.repo.authenticatedOwner(
        id,
        (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
      );
      final refs = await _sources(widget.repo, id, calendars);
      final stored = await vault.read(key: _key(id));
      if (!current || await widget.repo.diaryOwner() != id || !current) return;
      if (ticket != epoch || !front) return;
      owner = id;
      sources = refs;
      if (editingSource != null && !refs.containsKey(editingSource)) {
        dismissEditor();
      }
      if (next != null) {
        final value = jsonEncode(next);
        if (stored != raw && stored != value) {
          raw = stored;
          preview = null;
          error = '安排已变化，请重新预览';
          return;
        }
        if (check != null && !refs.containsKey(check)) {
          error = '原安排已变化，不能保存';
          return;
        }
        await vault.write(key: _key(id), value: value);
        raw = value;
        title.clear();
        preview = null;
        error = '已保存到本机';
      } else {
        raw = stored;
      }
    } catch (_) {
      sources = {};
      dismissEditor();
      error = '未能核对或保存，请联网重试';
    } finally {
      if (current) {
        setState(() {
          busy = false;
        });
        if (front && ticket != epoch) unawaited(refresh());
      }
    }
  }

  Widget action(String label, VoidCallback run) =>
      TextButton(onPressed: busy ? null : run, child: Text(label));
  void buildPreview() {
    final d = parseWall(date.text);
    setState(() {
      preview = null;
      if (d == null || source == '' && title.text.trim().isEmpty) {
        error = '请填写名称及有效日期时间（1901–2088）';
        return;
      }
      error = '';
      draftId = const Uuid().v4();
      preview = RepeatPlan(
        source == '' ? title.text.trim() : '',
        source,
        mode,
        zone,
        d,
        alert,
      );
    });
  }

  Future<void> edit(String key, RepeatPlan plan, int i) async {
    final input = TextEditingController(
      text: _stamp(plan.wall(i) ?? plan.dates[i]),
    );
    final slots = overlaps(key)..addAll(reminderSlots([plan.change(i, null)]));
    editingSource = plan.source;
    final snapshot = raw;
    final result = await showDialog<DateTime>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final d = parseWall(input.text, lastYear: 2100);
          final instants = d == null ? <DateTime>[] : resolveWall(d, plan.zone);
          return AlertDialog(
            title: const Text('只修改本次'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (plan.alert && slots.contains(instants.firstOrNull))
                  const Text('提醒重合，同一分钟只提醒一次'),
                TextField(controller: input, onChanged: (_) => update(() {})),
                Text(
                  instants.isEmpty
                      ? '日期无效或处于跳时空档'
                      : '${plan.zone} → 本机 ${_stamp(instants.first.toLocal())}${instants.length > 1 ? '（回拨取首次）' : ''}',
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('返回'),
              ),
              TextButton(
                onPressed: instants.isEmpty
                    ? null
                    : () => Navigator.pop(context, d),
                child: const Text('保存本次'),
              ),
            ],
          );
        },
      ),
    );
    editingSource = null;
    if (result != null && current) {
      if (snapshot != raw) {
        setState(() => error = '安排已变化，请重新核对');
        return;
      }
      await refresh(
        next: _decode(raw)..[key] = plan.change(i, result),
        check: plan.source,
      );
    }
  }

  Widget rows(RepeatPlan plan, {String? id}) {
    final slots = overlaps(id);
    return Column(
      children: [
        for (final i in plan.dates.asMap().keys)
          Builder(
            builder: (_) {
              final wall = plan.wall(i);
              final instants = plan.times(i);
              return ListTile(
                title: Text(
                  wall == null
                      ? '${_stamp(plan.dates[i])} 已跳过'
                      : '${_stamp(wall)} ${plan.mode == '农历每年' ? lunarLabel(wall) : ''}',
                ),
                subtitle: Text(
                  instants.isEmpty
                      ? (wall == null ? '不提醒' : '跳时空档，跳过')
                      : '本机 ${_stamp(instants.first.toLocal())} · UTC ${_stamp(instants.first)}${instants.length > 1 ? ' · 回拨取首次' : ''}${plan.alert
                            ? slots.contains(instants.first)
                                  ? ' · 提醒重合，只提醒一次'
                                  : ' · 到点提醒'
                            : ''}',
                ),
                trailing: id == null
                    ? null
                    : Wrap(
                        children: [
                          action('修改', () => edit(id, plan, i)),
                          if (wall != null)
                            action(
                              '跳过',
                              () => refresh(
                                next: _decode(raw)..[id] = plan.change(i, null),
                                check: plan.source,
                              ),
                            ),
                        ],
                      ),
              );
            },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final plans = _decode(raw);
    final p = preview;
    final similar =
        p != null &&
        plans.values.any(
          (e) =>
              e.source == p.source &&
              (p.source != '' ||
                  e.title == p.title ||
                  p.mode == '农历每年' &&
                      lunarLabel(p.anchor) == lunarLabel(e.anchor)),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('重复安排')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            '仅本人本机，共 12 次。不更改原事项、家务确认或系统日历。月末不足取末日，闰月缺失取同名常月。节假日可逐次跳过。',
          ),
          if (error != '') Text(error),
          if (busy) const LinearProgressIndicator(),
          action('重新核对', () => refresh()),
          if (sources.containsKey(source)) ...[
            if (source == '')
              TextField(
                controller: title,
                maxLength: 48,
                decoration: const InputDecoration(labelText: '安排名称'),
                onChanged: (_) => setState(() => preview = null),
              )
            else
              Text(sources[source]!),
            TextField(
              controller: date,
              decoration: const InputDecoration(
                labelText: '首次 · 公历 YYYY-MM-DD HH:mm',
              ),
              onChanged: (_) => setState(() => preview = null),
            ),
            Wrap(
              children: [
                for (final m in ['每周', '每月', '每年', '农历每年'])
                  ChoiceChip(
                    label: Text(m),
                    selected: mode == m,
                    onSelected: (_) => setState(() {
                      mode = m;
                      preview = null;
                    }),
                  ),
              ],
            ),
            DropdownButton<String>(
              value: zone,
              isExpanded: true,
              items: [
                for (final z in [
                  'Asia/Shanghai',
                  'Asia/Tokyo',
                  'Europe/London',
                  'America/New_York',
                  'America/Los_Angeles',
                  'Australia/Sydney',
                  'UTC',
                ])
                  DropdownMenuItem(value: z, child: Text(z)),
              ],
              onChanged: (z) => setState(() {
                zone = z!;
                preview = null;
              }),
            ),
            SwitchListTile(
              title: const Text('每次到点提醒'),
              subtitle: const Text(
                '仅前台联网检查。请允许系统通知、打开「到期」并关闭仅私人待办。静默时段不提醒，同一分钟合并，过时不补发。',
              ),
              value: alert,
              onChanged: (v) => setState(() {
                alert = v;
                preview = null;
              }),
            ),
            action('预览日期和提醒', buildPreview),
            if (p != null) ...[
              if (similar) const Text('有相似安排，请核对后决定是否保留'),
              rows(p),
              action(
                similar ? '仍保留这组' : '保存重复安排',
                () => refresh(next: plans..[draftId] = p, check: p.source),
              ),
            ],
          ] else if (!busy)
            const Text('暂不能核对原安排'),
          for (final e in plans.entries)
            ExpansionTile(
              key: ValueKey(e.key),
              title: Text(
                e.value.source == ''
                    ? e.value.title
                    : sources[e.value.source] ?? '原安排待核对',
              ),
              subtitle: Text('${e.value.mode} · ${e.value.zone}'),
              children: [
                if (sources.containsKey(e.value.source))
                  rows(e.value, id: e.key),
                action('取消整组', () => refresh(next: plans..remove(e.key))),
              ],
            ),
        ],
      ),
    );
  }
}
