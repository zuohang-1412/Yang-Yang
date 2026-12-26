import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

bool pickupOverlap(DateTime at, DateTime start, DateTime end) =>
    !at.isBefore(start) && at.isBefore(end);

typedef Window = (int, int);

List<Window> ownWindows(CalendarHome home) => [
  for (final e in home.events)
    if (e.owner == home.selfRef && e.start < e.end) (e.start, e.end),
];

class PickupConflicts extends StatefulWidget {
  const PickupConflicts(
    this.repo,
    this.owner,
    this.rows,
    this.online, {
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final List<PickupView> rows;
  final bool online;
  @override
  State<PickupConflicts> createState() => _Conflicts();
}

class _Conflicts extends State<PickupConflicts> {
  bool enabled = false,
      manual = false,
      reading = false,
      saving = false,
      ready = false;
  int until = 0, updated = 0, generation = 0;
  String warning = '';
  // 只留本人时段和接送时刻，不落盘地点、成员、标题或任务标识。
  List<(int, List<Window>)> samples = [];
  DateTime local(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);
  String stamp(int ms) => local(ms).toString().substring(0, 16);
  int get now => DateTime.now().millisecondsSinceEpoch;
  List<PickupView> get own => widget.rows
      .where(
        (r) =>
            r.side == 'owner' &&
            !r.closed &&
            (r.activeRef.isNotEmpty || r.pendingRef.isNotEmpty),
      )
      .toList();
  @override
  void initState() {
    super.initState();
    restore();
  }

  Future<void> restore() async {
    try {
      final raw = await widget.repo.pickupRule(widget.owner);
      if (!mounted) return;
      if (raw != null) {
        final data = jsonDecode(raw);
        until = data['until'];
        updated = data['updated'];
        samples = [
          for (final row in data['rows'])
            (
              row[0] as int,
              <Window>[for (final w in row[1]) (w[0] as int, w[1] as int)],
            ),
        ];
        enabled = true;
      }
    } catch (_) {
      warning = '本机提醒设置读取失败，请重新设置';
    }
    if (mounted) {
      setState(() => ready = true);
      refresh();
    }
  }

  @override
  void didUpdateWidget(PickupConflicts old) {
    super.didUpdateWidget(old);
    if (old.rows != widget.rows || old.online != widget.online) {
      generation++;
      reading = false;
      refresh();
    }
  }

  Future<void> persist() async {
    final value = enabled
        ? jsonEncode({
            'until': until,
            'updated': updated,
            'rows': [
              for (final s in samples)
                [
                  s.$1,
                  [
                    for (final w in s.$2) [w.$1, w.$2],
                  ],
                ],
            ],
          })
        : '';
    await widget.repo.pickupRule(widget.owner, save: value);
  }

  Future<void> configure(bool on, int pause) async {
    generation++;
    setState(() {
      reading = false;
      saving = true;
      enabled = on;
      manual = false;
      until = pause;
      warning = '';
      if (!on) {
        samples = [];
        updated = 0;
      }
    });
    try {
      await persist();
    } catch (_) {
      if (mounted) warning = '设置未保存，重新进入后请核对';
    }
    if (!mounted) return;
    setState(() => saving = false);
    if (warning.isEmpty) refresh();
  }

  Future<void> refresh() async {
    if (!ready ||
        saving ||
        reading ||
        !widget.online ||
        (!enabled && !manual)) {
      return;
    }
    final id = ++generation;
    reading = true;
    try {
      final rows = own;
      final next = <(int, List<Window>)>[];
      if (rows.isNotEmpty) {
        final windows = await widget.repo
            .authenticatedOwner(widget.owner, (api, t) async {
              final spaces = await api.localFamilies(t);
              if (!mounted || generation != id) throw StateError('已失效');
              final homes = await api.readCalendar(
                const CalendarSearch(query: ''),
                t,
              );
              return {
                for (final f in spaces.items)
                  for (final h in homes.items)
                    if (h.selfRef == f.member) f.familyId: ownWindows(h),
              };
            })
            .timeout(const Duration(seconds: 4));
        if (!mounted || generation != id) return;
        for (final r in rows) {
          final at = DateTime.parse(r.at).toLocal();
          final day = DateUtils.dateOnly(at);
          final end = DateTime(day.year, day.month, day.day + 1);
          final list = windows[r.familyId];
          if (list == null) throw StateError('日历不可用');
          next.add((
            at.millisecondsSinceEpoch,
            [
              for (final w in list)
                if (w.$1 < end.millisecondsSinceEpoch &&
                    w.$2 > day.millisecondsSinceEpoch)
                  w,
            ],
          ));
        }
      }
      final changed = samples.toString() != next.toString();
      samples = next;
      updated = now;
      warning = '';
      if (enabled && changed) await persist();
    } catch (_) {
      if (mounted && generation == id) warning = '日历未能更新，请手动核对';
    } finally {
      if (mounted && generation == id) setState(() => reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paused = until < 0 || until > now;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          title: const Text('接送冲突提醒'),
          subtitle: const Text('只在本页比对同一家中本人创建的日历时段。关闭会清除本机对照。'),
          value: enabled,
          onChanged: !ready || saving ? null : (v) => configure(v, 0),
        ),
        if (warning.isNotEmpty) Text(warning),
        Wrap(
          children: [
            TextButton(
              onPressed: !ready || saving
                  ? null
                  : () {
                      setState(() => manual = !manual);
                      if (manual) {
                        refresh();
                      } else if (!enabled) {
                        generation++;
                        reading = false;
                        samples = [];
                        updated = 0;
                      }
                    },
              child: Text(manual ? '收起对照' : '手动对照日历'),
            ),
            if (enabled && !paused) ...[
              TextButton(
                onPressed: saving ? null : () => configure(true, now + 3600000),
                child: const Text('延后一小时'),
              ),
              TextButton(
                onPressed: saving ? null : () => configure(true, -1),
                child: const Text('静音'),
              ),
            ],
            if (enabled && paused)
              TextButton(
                onPressed: saving ? null : () => configure(true, 0),
                child: Text(
                  until < 0 ? '已静音 · 恢复提醒' : '延后至 ${stamp(until)} · 恢复提醒',
                ),
              ),
          ],
        ),
        if (enabled || manual) ...[
          if (!widget.online || warning.isNotEmpty)
            const Text('仅供回看上次时刻，接送权限和安排须联网重新核对。'),
          if (updated > 0) Text('本人日历与接送 · 最近更新 ${stamp(updated)}'),
          if (updated > 0 && samples.isEmpty) const Text('上次核对时暂无未来接送'),
          for (final s in samples)
            if (s.$1 > now) ...[
              if (manual) Text('接送 ${stamp(s.$1)} · 当天本人安排 ${s.$2.length} 项'),
              for (final w in s.$2)
                if (manual ||
                    enabled &&
                        !paused &&
                        pickupOverlap(local(s.$1), local(w.$1), local(w.$2)))
                  ExpansionTile(
                    title: Text(
                      enabled &&
                              !paused &&
                              pickupOverlap(
                                local(s.$1),
                                local(w.$1),
                                local(w.$2),
                              )
                          ? '时间重叠 · ${stamp(s.$1)} · 查看依据'
                          : '${stamp(w.$1)} 至 ${stamp(w.$2)}',
                    ),
                    children: [
                      Text(
                        '接送时刻落在开始至结束前才提醒，含开始、不含结束。本人日历 ${stamp(w.$1)} 至 ${stamp(w.$2)}。不会通知接送人或自动改派。',
                      ),
                    ],
                  ),
            ],
        ],
      ],
    );
  }
}
