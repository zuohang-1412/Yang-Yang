import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'medication_plan.dart';
import 'visit_timeline.dart';

String _stamp(String raw) {
  if (raw.isEmpty || raw.length == 10) return raw;
  return DateTime.parse(raw).toLocal().toString().substring(0, 19);
}

class _Event {
  _Event(
    this.category,
    this.detail,
    this.author,
    this.at,
    this.saved, {
    this.appointment = false,
    this.attached = false,
    this.old = false,
    this.remind = true,
  });
  final String category, detail, author, at, saved;
  final bool appointment, attached, old, remind;
  String get sort => _stamp(at.isEmpty ? saved : at);
  String get day => sort.split(' ').first;
  String get text => [
    if (at.isNotEmpty) '${appointment ? "预约" : "发生"} ${_stamp(at)}',
    if (saved.isNotEmpty) '登记 ${_stamp(saved)}',
    if (author.isNotEmpty) author.startsWith('记录人 ') ? author : '记录人 $author',
    detail,
    if (attached) '含附件 · 在就医记录核验后查看',
  ].join('\n');
}

Future<List<_Event>> _local(
  IdentityRepository repo,
  String me,
  int revision,
  LetterChild? child,
  bool Function() live,
) async {
  final target = child?.target ?? 'self';
  Future<bool> verify() async =>
      live() &&
      (child == null
          ? await repo.authenticatedOwner(
              me,
              (api, t) async => (await api.myProfile(t)).yangyangId == me,
            )
          : (await repo.letterChildren(me, revision)).contains(child)) &&
      live();
  final visits = await localVisits(me, target, verify);
  final replaced = visits.map((e) => e.previous).toSet();
  final rows = <_Event>[];
  for (final e in visits) {
    if (e.author != me) throw const FormatException();
    final old = replaced.contains(e.id);
    rows.add(
      _Event(
        '就医',
        '${old
            ? "已更正 · "
            : e.previous != null
            ? "更正 · "
            : ""}${e.kind} · ${e.value} ${e.unit} · ${e.source} · #${e.id.substring(0, 8)}${e.previous == null ? '' : ' 更正自 #${e.previous!.substring(0, 8)}'}',
        e.author,
        e.at.toIso8601String(),
        e.saved.toIso8601String(),
        appointment: e.kind == '复诊安排',
        attached: !old && e.attached,
        old: old,
      ),
    );
  }
  if (child == null) {
    void diary(
      String title,
      List<String> labels,
      Map<String, List<String>> days,
    ) {
      for (final d in days.entries) {
        rows.add(
          _Event(
            title,
            [
              for (var i = 0; i < labels.length; i++)
                if (d.value[i].isNotEmpty) '${labels[i]} ${d.value[i]}',
            ].join(' · '),
            me,
            d.key,
            '',
          ),
        );
      }
    }

    final stage = await repo.personalStage(me, revision);
    if (stage == PersonalStage.pregnant) {
      final checks = await repo.checks(me, revision, active: live);
      for (final time in checks.times) {
        rows.add(
          _Event(
            '产检',
            '产检安排',
            me,
            time,
            '',
            appointment: true,
            remind: checks.remind,
          ),
        );
      }
      final folder = await repo.preparation(
        me,
        revision,
        active: live,
        report: true,
      );
      for (final report in folder.records) {
        rows.add(
          _Event(
            '产检',
            [
              '未注明日期 · 原图请回孕期检查报告查看',
              report.fields.first,
              for (final row in report.checked!) row.join(" "),
            ].join("\n"),
            me,
            '',
            '',
          ),
        );
      }
    }
    if (stage == PersonalStage.period) {
      diary('女性健康', [
        '流量',
        '疼痛',
        '体温 ℃',
        '分泌物',
        '情绪',
        '试纸',
        '状态',
        '来源',
      ], (await repo.cycleLog(me, revision, active: live)).days);
    }
    diary('女性健康', [
      '围绝经期感受',
      '睡眠',
      '就诊问题',
    ], (await repo.healthLog(me, revision, active: live)).days);
  }
  var shared = <MedicationFact>[];
  var plan = MedicationPlan({});
  final meds = await repo.medication(
    target,
    child?.label ?? '本人',
    revision,
    live,
    receive: child == null ? null : (items) => shared = items,
    readPlan: (s) => plan = MedicationPlan(jsonDecode(s)),
  );
  for (final m in meds) {
    if (m['withdrawing'] == true ||
        shared.any((s) => s.mine && s.id == m['syncId'])) {
      continue;
    }
    final old = m['undone'] != null;
    rows.add(
      _Event(
        '用药',
        '${m["name"]}${old ? " · 已撤销 ${_stamp(m["undone"])}" : ""}',
        m['author'],
        m['at'],
        m['confirmed'] ?? '',
        old: old,
      ),
    );
  }
  for (final m in shared) {
    if (m.withdrawn.isEmpty &&
        !meds.any(
          (r) => m.mine && r['syncId'] == m.id && r['withdrawing'] == true,
        )) {
      rows.add(
        _Event('用药', '家人共享 · ${m.name}', m.author, m.occurred, m.confirmed),
      );
    }
  }
  for (final s in plan.slots(DateTime.now())) {
    if (s.status(meds) == '待确认') {
      rows.add(
        _Event(
          '用药',
          '用药计划 · ${s.name}',
          me,
          s.due.toIso8601String(),
          '',
          appointment: true,
        ),
      );
    }
  }
  return rows;
}

class HealthTimeline extends StatefulWidget {
  const HealthTimeline(this.repo, this.me, this.owner, {super.key});
  final IdentityRepository repo;
  final String me, owner;
  @override
  State<HealthTimeline> createState() => _TimelineState();
}

class _TimelineState extends State<HealthTimeline> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  Timer? timer, expiry;
  int generation = 0;
  List<_Event>? rows;
  List<GrowthCard> cards = [];
  GrowthCard? selected;
  LetterChild? localChild;
  bool locked = false, summary = false;
  String category = '', message = '';
  final date = TextEditingController();
  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  void clear() {
    generation++;
    timer?.cancel();
    expiry?.cancel();
    rows = null;
    localChild = null;
    cards = [];
    summary = false;
    category = '';
    date.clear();
    message = '';
  }

  void lock() => setState(() {
    clear();
    locked = true;
    selected = null;
  });
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    clear();
    date.dispose();
    super.dispose();
  }

  Future<void> load({
    GrowthCard? child,
    bool poll = false,
    bool preview = false,
  }) async {
    if (locked) return;
    final filter = category, day = date.text;
    if (!poll) {
      setState(() {
        clear();
        selected = child;
      });
    }
    final stamp = generation;
    bool live() => mounted && !locked && generation == stamp;
    void deny() {
      if (live()) {
        setState(() {
          clear();
          selected = null;
          message = '无法核实权限或连接，请重新选择';
        });
      }
    }

    final repo = widget.repo, me = widget.me;
    final self = widget.owner == me;
    final body = HealthSelection(
      owner: widget.owner,
      target: child?.ticket ?? '',
    );
    Future<HealthHistory> fetch() =>
        repo.authenticatedOwner(me, (api, t) => api.healthTimeline(body, t));
    Future<void> read() async {
      final first = await fetch();
      if (!live()) return;
      final options = self
          ? (await repo.authenticatedOwner(
              me,
              (api, t) => api.myGrowth(t),
            )).items
          : <GrowthCard>[];
      if (!live()) return;
      final target = first.localTarget;
      LetterChild? local;
      final events = <_Event>[];
      if (target.isNotEmpty) {
        if (!self || (target == 'self') != (child == null)) {
          throw const FormatException();
        }
        if (child != null) {
          local = (await repo.letterChildren(
            me,
            revision,
          )).singleWhere((e) => e.target == target);
        }
        if (!live()) return;
        events.addAll(await _local(repo, me, revision, local, live));
      }
      if (!live()) return;
      final data = await fetch();
      if (!live()) return;
      if (data.localTarget != target) throw const FormatException();
      if (data.until.isNotEmpty) {
        final left = DateTime.parse(data.until).difference(DateTime.now());
        if (left <= Duration.zero) throw const FormatException();
        expiry?.cancel();
        expiry = Timer(left, deny);
      }
      for (final e in data.items) {
        events.add(
          _Event(
            e.category,
            e.occurred.isEmpty && e.category != '成长' && e.category != '疫苗'
                ? '健康手记 · ${e.value}'
                : e.value,
            e.author,
            e.occurred,
            e.recorded,
            appointment: e.appointment,
          ),
        );
      }
      events.sort((a, b) => b.sort.compareTo(a.sort));
      // A revoked filter must never silently expand to all categories.
      final chosen = preview ? filter : category;
      if (chosen.isNotEmpty && !events.any((e) => e.category == chosen)) {
        deny();
        return;
      }
      setState(() {
        if (preview) {
          summary = true;
          date.text = day;
          category = filter;
        }
        rows = events;
        cards = options;
        localChild = local;
      });
      timer = Timer(
        const Duration(seconds: 2),
        () => load(child: child, poll: true),
      );
    }

    try {
      await read().timeout(const Duration(seconds: 5));
    } catch (_) {
      deny();
    }
  }

  Future<void> visits() async {
    final child = selected, local = localChild;
    if (locked ||
        rows == null ||
        widget.me != widget.owner ||
        (child != null && local == null)) {
      return;
    }
    setState(clear);
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VisitTimeline(widget.repo, widget.me, local),
      ),
    );
    if (mounted && !locked) load(child: child);
  }

  @override
  Widget build(BuildContext context) {
    final data = rows;
    final day = date.text.trim();
    final shown =
        data
            ?.where(
              (r) =>
                  (!summary || !r.old) &&
                  (day.isEmpty || r.day == day) &&
                  (category.isEmpty || category == r.category),
            )
            .toList() ??
        [];
    return Scaffold(
      appBar: AppBar(title: const Text('家庭健康时间轴')),
      body: locked
          ? const Center(child: Text('时间轴已锁定，请返回重开'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (data == null && message.isEmpty)
                    const LinearProgressIndicator(),
                  if (message.isNotEmpty) ...[
                    Text(message),
                    OutlinedButton(
                      onPressed: () => load(),
                      child: const Text('重试'),
                    ),
                  ],
                  if (data != null) ...[
                    if (cards.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('本人'),
                            selected: selected == null,
                            onSelected: (_) => load(),
                          ),
                          for (final c in cards)
                            ChoiceChip(
                              label: Text('${c.child} · ${c.family}'),
                              selected: c.ticket == selected?.ticket,
                              onSelected: (_) => load(child: c),
                            ),
                        ],
                      ),
                    Text(
                      selected == null
                          ? '档案 · ${widget.owner}'
                          : '档案 · ${selected!.child} · ${selected!.family}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Text('按本地日期回看。仅有登记时间的手记按登记日排列。产检报告需本人开启孕期后查看。'),
                    TextField(
                      controller: date,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      decoration: const InputDecoration(
                        labelText: '日期 YYYY-MM-DD，留空看全部',
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final c in {'', ...data.map((e) => e.category)})
                          ChoiceChip(
                            label: Text(c.isEmpty ? '全部' : c),
                            selected: category == c,
                            onSelected: (_) => setState(() => category = c),
                          ),
                      ],
                    ),
                    OutlinedButton(
                      onPressed: () {
                        if (summary) {
                          setState(() => summary = false);
                        } else {
                          load(child: selected, preview: true);
                        }
                      },
                      child: Text(summary ? '返回时间轴' : '预览就诊摘要'),
                    ),
                    if (summary)
                      Text('就诊摘要 · ${shown.length} 条 · 已排除被更正或撤销的原记录'),
                    if (shown.any((e) => e.attached))
                      OutlinedButton(
                        onPressed: visits,
                        child: const Text('核对就医附件'),
                      ),
                    if (shown.isEmpty) const Text('没有符合条件的可见记录'),
                    for (final e in shown)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.appointment &&
                                        e.remind &&
                                        !e.old &&
                                        e.day.compareTo(
                                              medicationDay(DateTime.now()),
                                            ) >=
                                            0
                                    ? '${e.category} · 页内提醒'
                                    : e.category,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(e.text),
                            ],
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }
}
