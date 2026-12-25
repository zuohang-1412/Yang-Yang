import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

DateTime periodStart(DateTime d, int mode) => DateTime(
  d.year,
  d.month,
  mode == 2 ? 1 : d.day - (mode == 1 ? d.weekday - 1 : 0),
);
DateTime step(DateTime d, int mode, int delta) => DateTime(
  d.year,
  d.month + (mode == 2 ? delta : 0),
  d.day + (mode == 2 ? 0 : delta * (mode == 1 ? 7 : 1)),
);
String stamp(DateTime d) => d.toString().substring(0, 16);

class Fact {
  Fact(
    this.at,
    this.kind, {
    this.end,
    this.notes = const [],
    this.detail = '',
    this.unit = '',
    this.amount = 0,
  });
  final DateTime at;
  final DateTime? end;
  final List<NightNote> notes;
  final String kind, detail, unit;
  final double amount;
  bool get night =>
      kind == '喂养' &&
      const {'毫升', '分钟'}.contains(unit) &&
      (at.hour >= 22 || at.hour < 6);
  bool overlaps(DateTime a, DateTime b) =>
      at.isBefore(b) && (end?.isAfter(a) ?? !at.isBefore(a));
  double minutes(DateTime a, DateTime b) {
    if (!overlaps(a, b)) return 0;
    var cursor = at.isBefore(a) ? a : at;
    final stop = end!.isAfter(b) ? b : end!;
    var elapsed = Duration.zero;
    for (final n in notes) {
      if (n.disputed) continue;
      final wake = DateTime.parse(n.occurred).toLocal();
      if (!wake.isBefore(stop)) break;
      if (wake.isAfter(cursor)) elapsed += wake.difference(cursor);
      final resume = DateTime.parse(n.resumed).toLocal();
      if (resume.isAfter(cursor)) cursor = resume;
    }
    if (cursor.isBefore(stop)) elapsed += stop.difference(cursor);
    return elapsed.inMicroseconds / 60000000;
  }
}

List<Fact> facts(
  List<FeedEntry> food,
  List<MilkEntry> milk,
  List<FinishedSleep> sleep,
  List<Map<String, dynamic>> local,
) {
  DateTime time(String s) => DateTime.parse(s).toLocal();
  return [
    for (final r in food)
      if (r.mergedInto.isEmpty)
        Fact(
          time(r.occurred),
          '喂养',
          unit: r.unit,
          amount: r.amount,
          detail: '手录 · ${r.amount} ${r.unit} · ${r.author}',
        ),
    for (final r in milk)
      if (r.kind == '亲喂')
        Fact(
          time(r.occurred),
          '喂养',
          unit: '分钟',
          amount: (r.leftSeconds + r.rightSeconds) / 60,
          detail:
              '亲喂 · 左 ${r.leftSeconds} 秒 · 右 ${r.rightSeconds} 秒 · ${r.author}',
        ),
    for (final r in sleep)
      Fact(
        time(r.occurred),
        '睡眠',
        end: time(r.ended),
        notes: r.notes,
        detail: '至 ${stamp(time(r.ended))} · ${r.author}',
      ),
    for (final r in local)
      if (diaperKinds.contains(r['kind']))
        Fact(
          DateTime.fromMillisecondsSinceEpoch(r['time']),
          '尿布',
          detail: '${r["kind"]} · 仅本人本机',
        ),
  ]..sort((a, b) => b.at.compareTo(a.at));
}

DateTime? estimate(Iterable<DateTime> times) {
  final t = times.toSet().toList()..sort((a, b) => b.compareTo(a));
  return t.length < 3 ? null : t.first.add(t.first.difference(t[2]) ~/ 2);
}

class Forecast extends StatefulWidget {
  const Forecast(
    this.repo,
    this.times,
    this.label, {
    super.key,
    this.controls = false,
  });
  final IdentityRepository repo;
  final Iterable<DateTime> times;
  final String label;
  final bool controls;
  @override
  State<Forecast> createState() => _ForecastState();
}

class _ForecastState extends State<Forecast> {
  static final changes = ValueNotifier(0);
  void changed() {
    if (mounted) {
      setState(() => hidden = null);
      load();
    }
  }

  @override
  void dispose() {
    changes.removeListener(changed);
    super.dispose();
  }

  bool? hidden;
  bool saving = false;
  final revision = IdentityRepository.sessionRevision.value;
  String? owner;
  @override
  void initState() {
    super.initState();
    changes.addListener(changed);
    load();
  }

  Future<void> load([bool? value]) async {
    final version = changes.value;
    if (saving) return;
    saving = true;
    try {
      final id = await widget.repo.diaryOwner();
      if (!mounted ||
          id == null ||
          revision != IdentityRepository.sessionRevision.value ||
          (owner != null && id != owner)) {
        return;
      }
      owner = id;
      final h = await widget.repo.hideForecast(id, value: value);
      if (value != null) changes.value++;
      if (version != changes.value) return;
      if (mounted && revision == IdentityRepository.sessionRevision.value) {
        setState(() => hidden = h);
      }
    } catch (_) {
      if (mounted) setState(() => hidden = null);
    } finally {
      saving = false;
      if (mounted && version != changes.value) load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (hidden == null ||
        revision != IdentityRepository.sessionRevision.value) {
      return const SizedBox.shrink();
    }
    final next = estimate(widget.times);
    return Column(
      children: [
        if (widget.controls)
          SwitchListTile(
            title: const Text('隐藏作息预测'),
            value: hidden!,
            onChanged: load,
          ),
        if (!hidden!)
          Text(
            '下次提醒（预估） · ${widget.label}\n${next == null
                ? "样本不足，需三次不同时间的实记"
                : next.isBefore(DateTime.now())
                ? "上次预估已过，等待新记录"
                : stamp(next)}\n按最近两次间隔均值，仅供参考，不设闹钟。',
          ),
      ],
    );
  }
}

class CareTrends extends StatefulWidget {
  const CareTrends(this.repo, this.owner, this.child, {super.key});
  final IdentityRepository repo;
  final String owner;
  final LetterChild child;
  @override
  State<CareTrends> createState() => _TrendsState();
}

class _TrendsState extends State<CareTrends> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  Timer? timer;
  int epoch = 0, mode = 0;
  DateTime day = DateTime.now();
  int? selected;
  String kind = '喂养';
  List<Fact>? rows;
  bool denied = false, foreground = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    refresh();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    setState(() {
      rows = null;
      denied = true;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> refresh({bool checkOnly = false}) async {
    timer?.cancel();
    final ticket = ++epoch;
    bool live() =>
        mounted &&
        foreground &&
        ticket == epoch &&
        revision == IdentityRepository.sessionRevision.value &&
        scope == IdentityRepository.receiptScope.value;
    final target = widget.child.target;
    Future<bool> verify() async =>
        live() &&
        (await widget.repo.letterChildren(widget.owner, revision)).any(
          (c) => c.target == target && c.storyRef == widget.child.storyRef,
        ) &&
        live();
    if (!live()) return;
    try {
      if (checkOnly) {
        if (!await verify().timeout(const Duration(seconds: 5)) && live()) {
          clear();
        }
      } else {
        setState(() {
          rows = null;
          denied = false;
        });
        final body = FeedScope(target: target);
        final data = await widget.repo.authenticated((api, t) async {
          final food = await api.feedHistory(body, t);
          if (!live()) throw StateError('session');
          final milk = await api.milkHistory(body, t);
          if (!live()) throw StateError('session');
          final sleep = await api.sleepTrend(body, t);
          final local = await localCare(widget.owner, target, verify);
          return facts(food.items, milk.items, sleep.history, local);
        });
        if (live()) {
          setState(() {
            rows = data;
            denied = false;
          });
        }
      }
    } catch (_) {
      if (live()) clear();
    }
    if (live()) {
      timer = Timer(const Duration(seconds: 5), () => refresh(checkOnly: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = rows;
    return Scaffold(
      appBar: AppBar(
        title: const Text('照护趋势'),
        actions: [
          IconButton(
            tooltip: '刷新实记',
            onPressed: data == null ? null : refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: data == null
          ? Center(
              child: denied
                  ? TextButton(
                      onPressed: refresh,
                      child: const Text('未能核验权限，点此重试'),
                    )
                  : const CircularProgressIndicator(),
            )
          : chart(data),
    );
  }

  Widget chart(List<Fact> data) {
    final start = periodStart(day, mode), end = step(start, mode, 1);
    final bounds = mode == 0
        ? [
            for (var i = 0; i < 24; i += 4)
              DateTime(start.year, start.month, start.day, i),
            end,
          ]
        : [for (var d = start; d.isBefore(end); d = step(d, 0, 1)) d, end];
    final visible = data
        .where(
          (f) =>
              f.overlaps(start, end) &&
              (kind == '夜奶' ? f.night : f.kind == kind),
        )
        .toList();
    final totals = <String, double>{};
    for (final f in visible) {
      if (f.unit.isNotEmpty) {
        totals.update(f.unit, (v) => v + f.amount, ifAbsent: () => f.amount);
      }
    }
    final values = [
      for (var i = 0; i < bounds.length - 1; i++)
        visible.fold<double>(
          0,
          (v, f) =>
              v +
              (f.end != null
                  ? f.minutes(bounds[i], bounds[i + 1])
                  : f.overlaps(bounds[i], bounds[i + 1])
                  ? 1
                  : 0),
        ),
    ];
    final max = values.reduce((a, b) => a > b ? a : b);
    final index = selected;
    final timeline = index == null
        ? visible
        : visible.where((f) => f.overlaps(bounds[index], bounds[index + 1]));
    String show(double n) => n.toStringAsFixed(n == n.round() ? 0 : 2);
    final unit = kind == '睡眠' ? '分钟' : '次';
    void move(int delta) => setState(() {
      day = step(start, mode, delta);
      selected = null;
    });
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${widget.child.label} · 当前可读实记',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Forecast(
            widget.repo,
            data.where((f) => f.kind == '喂养').map((f) => f.at),
            '喂养',
            controls: true,
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final (i, s) in ['日', '周', '月'].indexed)
                ChoiceChip(
                  label: Text(s),
                  selected: mode == i,
                  onSelected: (_) => setState(() {
                    mode = i;
                    selected = null;
                  }),
                ),
            ],
          ),
          Row(
            children: [
              IconButton(
                tooltip: '上一期',
                onPressed: () => move(-1),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Text(
                  '${stamp(start).substring(0, 10)} 至 ${stamp(end.subtract(const Duration(seconds: 1))).substring(0, 10)}',
                ),
              ),
              IconButton(
                tooltip: '下一期',
                onPressed: end.isAfter(DateTime.now()) ? null : () => move(1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final s in ['喂养', '夜奶', '睡眠', '尿布'])
                ChoiceChip(
                  label: Text(s),
                  selected: kind == s,
                  onSelected: (_) => setState(() {
                    kind = s;
                    selected = null;
                  }),
                ),
            ],
          ),
          Text(
            '$kind · ${show(kind == '睡眠' ? values.reduce((a, b) => a + b) : visible.length.toDouble())} $unit',
          ),
          for (final e in totals.entries) Text('${show(e.value)} ${e.key}'),
          const Text('夜奶按 22:00 至次日 06:00。睡眠只计已结束的重叠时长，扣除已确认夜醒。尿布仅本人本机。点柱回查。'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final (i, v) in values.indexed)
                  TextButton(
                    key: ValueKey('bar$i'),
                    onPressed: () =>
                        setState(() => selected = index == i ? null : i),
                    child: Column(
                      children: [
                        Text(show(v)),
                        Container(
                          width: 22,
                          height: 3 + (max == 0 ? 0 : 68 * v / max),
                          color: index == i
                              ? Theme.of(context).colorScheme.tertiary
                              : Theme.of(context).colorScheme.primary,
                        ),
                        Text(
                          mode == 0
                              ? '${bounds[i].hour}时'
                              : '${bounds[i].day}日',
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => setState(() => selected = null),
            child: Text(
              index == null
                  ? '时间轴 · 全期'
                  : '时间轴 · ${stamp(bounds[index])} 起 · 查看全期',
            ),
          ),
          if (timeline.isEmpty) const Text('该时段没有可见实记'),
          for (final f in timeline)
            ListTile(
              title: Text('${stamp(f.at)} · ${f.night ? "夜奶" : f.kind}'),
              subtitle: Text(f.detail),
            ),
        ],
      ),
    );
  }
}
