import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'plan.dart';
import 'training_draft.dart';

class PlanEntry extends StatelessWidget {
  const PlanEntry(this.owner, this.repo, {super.key, this.now = DateTime.now});
  final DateTime Function() now;
  final String owner;
  final IdentityRepository repo;
  Widget get page => _Plans(this);

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.directions_walk),
    label: const Text('小家 · 运动'),
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => page)),
  );
}

class _Plans extends StatefulWidget {
  const _Plans(this.entry);
  final PlanEntry entry;
  @override
  State<_Plans> createState() => _PlansState();
}

class _PlansState extends State<_Plans> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final actual = TextEditingController(), feeling = TextEditingController();
  Outcome? outcome;
  bool logging = false;
  void clearLog() {
    logging = false;
    outcome = null;
    actual.clear();
    feeling.clear();
  }

  final duration = TextEditingController();
  late DateTime view = DateUtils.dateOnly(widget.entry.now());
  late DateTime target;
  String? raw, activity, message;
  TimeOfDay? start;
  bool opened = false, busy = false, editing = false;
  bool reviewing = false;
  Timer? midnight;
  void watchDay() {
    final now = widget.entry.now();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        setState(() {});
        watchDay();
      },
    );
  }

  int epoch = 0;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  DailyPlan? get current => decodePlans(raw)[planDay(view)];
  @override
  void initState() {
    super.initState();
    watchDay();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
  }

  void lock() {
    epoch++;
    duration.clear();
    clearLog();
    setState(() {
      raw = message = activity = null;
      start = null;
      reviewing = opened = editing = busy = false;
      view = DateUtils.dateOnly(widget.entry.now());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) lock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    midnight?.cancel();
    duration.dispose();
    actual.dispose();
    feeling.dispose();
    super.dispose();
  }

  Future<void> run([DailyPlan? save, Training? training]) async {
    if (busy || !valid) return;
    final ticket = epoch;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final data = await widget.entry.repo.dailyPlans(
        widget.entry.owner,
        save: save,
        training: training,
        original: current?.day,
        expected: raw,
      );
      if (!valid || ticket != epoch) return;
      decodePlans(data);
      raw = data;
      opened = true;
      clearLog();
      editing = false;
      if (save != null) view = target;
    } on StateError catch (e) {
      if (valid && ticket == epoch) message = e.message;
    } catch (_) {
      if (!valid || ticket != epoch) return;
      clearLog();
      raw = null;
      reviewing = opened = editing = false;
      message = '暂时无法打开，请联网核对本人成人资格和本机存储。';
    } finally {
      if (valid && ticket == epoch) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  void edit() {
    final p = current;
    target = view;
    activity = p?.activity;
    start = p == null
        ? null
        : TimeOfDay(hour: p.start ~/ 60, minute: p.start % 60);
    duration.text = p?.minutes.toString() ?? '';
    setState(() {
      editing = true;
      message = null;
    });
  }

  void save() {
    final minutes = int.tryParse(duration.text, radix: 10);
    final time = start;
    if (activity == null ||
        time == null ||
        minutes == null ||
        !RegExp(r'^[0-9]{1,4}$').hasMatch(duration.text)) {
      setState(() => message = '请选择项目、开始时间并填写可用分钟数。');
      return;
    }
    try {
      run(
        DailyPlan(
          planDay(target),
          activity!,
          time.hour * 60 + time.minute,
          minutes,
          null,
          current?.routine,
        ),
      );
    } on FormatException {
      setState(() => message = '至少安排 1 分钟，结束时间不能超过当天 24:00。');
    }
  }

  void beginLog() {
    final t = current!.training;
    setState(() {
      logging = true;
      message = null;
      outcome = t?.outcome;
      actual.text = t == null || t.outcome == Outcome.skipped
          ? ''
          : t.minutes.toString();
      feeling.text = t?.note ?? '';
    });
  }

  void submitLog() {
    final status = outcome;
    if (status == null) {
      setState(() => message = '请选择完成情况。');
      return;
    }
    final n = status == Outcome.skipped
        ? 0
        : RegExp(r'^[0-9]{1,4}$').hasMatch(actual.text)
        ? int.parse(actual.text)
        : -1;
    try {
      run(null, Training(status, n, feeling.text));
    } on FormatException {
      setState(() => message = '实练请填 1 至 1440 分钟，感受最多 200 个字符。');
    }
  }

  List<Widget> logForm() => [
    Text('${planDay(view)} · ${current!.summary}'),
    const Text('按当天实际情况登记。保存后保留原计划，只能更正实练。'),
    Wrap(
      spacing: 8,
      children: [
        for (final status in Outcome.values)
          ChoiceChip(
            label: Text(status.label),
            selected: status == outcome,
            onSelected: (_) => setState(() {
              outcome = status;
              message = null;
            }),
          ),
      ],
    ),
    if (outcome != Outcome.skipped)
      TextField(
        controller: actual,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(labelText: '实际时长（分钟）'),
      ),
    TextField(
      key: const ValueKey('feeling'),
      controller: feeling,
      maxLength: 200,
      enableSuggestions: false,
      autocorrect: false,
      decoration: const InputDecoration(labelText: '感受（选填）'),
    ),
    FilledButton(onPressed: submitLog, child: const Text('保存实练')),
    TextButton(
      onPressed: () => setState(() {
        clearLog();
        message = null;
      }),
      child: const Text('取消登记'),
    ),
  ];
  Widget recordTile(DailyPlan p) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text('${p.day} · ${p.activity}'),
    subtitle: Text(
      p.training == null
          ? '尚未登记'
          : '${p.training!.outcome.label} · 实练 ${p.training!.minutes} 分钟',
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => setState(() {
      view = DateTime.parse(p.day);
      reviewing = false;
      message = null;
    }),
  );

  List<Widget> review() {
    final week = TrainingWeek(raw, widget.entry.now());
    final previous = week.previous;
    return [
      Text('训练进展小结', style: Theme.of(context).textTheme.titleLarge),
      const Text('仅在本机统计，近七天含今天。'),
      Text(week.range, style: Theme.of(context).textTheme.titleMedium),
      Text(
        '七天实练 ${week.minutes} 分钟',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      Wrap(
        spacing: 12,
        children: [
          for (final o in Outcome.values) Text('${o.label} ${week.count(o)} 次'),
        ],
      ),
      if (week.pending > 0) Text('另有 ${week.pending} 条计划尚未登记'),
      const Divider(),
      Text('上周 · ${previous.range}'),
      Text(previous.priorSummary),
      const Divider(),
      if (week.days.values.nonNulls.isEmpty)
        const Text('这七天还没有计划')
      else
        for (final entry in week.days.entries)
          if (entry.value case final p?)
            recordTile(p)
          else
            Text('${entry.key} · 无计划'),
      if (previous.records.isNotEmpty)
        ExpansionTile(
          title: const Text('回查上周记录'),
          children: [
            for (final p in previous.days.values.nonNulls)
              if (p.training != null) recordTile(p),
          ],
        ),
      TextButton(
        onPressed: () => setState(() => reviewing = false),
        child: const Text('返回日计划'),
      ),
    ];
  }

  Widget dates() {
    final day = editing ? target : view;
    final today = DateUtils.dateOnly(widget.entry.now());
    void choose(DateTime d) => setState(() {
      if (editing) {
        target = d;
      } else {
        view = d;
      }
      message = null;
    });
    return Wrap(
      spacing: 8,
      children: [
        TextButton(onPressed: () => choose(today), child: const Text('今天')),
        TextButton(
          onPressed: () => choose(DateUtils.addDaysToDate(today, 1)),
          child: const Text('明天'),
        ),
        OutlinedButton(
          onPressed: () async {
            final ticket = epoch;
            final date = await showDatePicker(
              context: context,
              initialDate: editing && day.isBefore(today) ? today : day,
              firstDate: editing ? today : DateTime(1),
              lastDate: day.year > today.year + 5
                  ? day
                  : DateTime(today.year + 5, 12, 31),
            );
            if (valid && epoch == ticket && date != null) choose(date);
          },
          child: Text(planDay(day)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('我的运动计划')),
    body: SafeArea(
      child: AbsorbPointer(
        absorbing: busy,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('仅本人在这台设备查看 · 计划不计入实练'),
              const SizedBox(height: 16),
              if (!valid)
                const Text('账号已切换，请返回。')
              else if (!opened)
                FilledButton(
                  onPressed: () => run(),
                  child: const Text('我已成年，查看本人计划'),
                )
              else ...[
                if (reviewing)
                  ...review()
                else if (logging)
                  ...logForm()
                else ...[
                  if (!editing)
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () async {
                              final result = await Navigator.push<String>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => TrainingDraft(
                                    widget.entry.repo,
                                    widget.entry.owner,
                                    raw,
                                    revision,
                                  ),
                                ),
                              );
                              if (valid && result != null) {
                                setState(() {
                                  raw = result;
                                  opened = true;
                                  view = DateUtils.dateOnly(widget.entry.now());
                                  message = '已保存当天计划';
                                });
                              }
                            },
                      child: const Text('AI 生成训练草稿'),
                    ),
                  if (!editing)
                    OutlinedButton(
                      onPressed: () async {
                        final ticket = epoch;
                        await run();
                        if (valid &&
                            ticket == epoch &&
                            opened &&
                            message == null) {
                          setState(() => reviewing = true);
                        }
                      },
                      child: const Text('回顾七天进展'),
                    ),
                  if (editing) const Text('安排日期与空闲时段'),
                  dates(),
                  const Divider(),
                  if (editing) ...[
                    if (current?.routine != null)
                      Text('组合训练 · ${current!.minutes} 分钟，改期保留动作和时长')
                    else ...[
                      const Text('选择熟悉的项目'),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final a in DailyPlan.activities)
                            ChoiceChip(
                              label: Text(a),
                              selected: a == activity,
                              onSelected: (_) => setState(() => activity = a),
                            ),
                        ],
                      ),
                    ],
                    OutlinedButton(
                      onPressed: () async {
                        final ticket = epoch;
                        final time = await showTimePicker(
                          context: context,
                          initialTime:
                              start ?? const TimeOfDay(hour: 18, minute: 0),
                        );
                        if (valid && ticket == epoch && time != null) {
                          setState(() => start = time);
                        }
                      },
                      child: Text(start?.format(context) ?? '选择开始时间'),
                    ),
                    if (current?.routine == null)
                      TextField(
                        controller: duration,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: '可用时长（分钟）',
                        ),
                      ),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: save, child: const Text('保存计划')),
                    TextButton(
                      onPressed: () => setState(() {
                        editing = false;
                        message = null;
                      }),
                      child: const Text('取消修改'),
                    ),
                  ] else ...[
                    Text(
                      current?.summary ?? '这天还没有计划',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 16),
                    Text('累计实练 ${totalMinutes(raw)} 分钟'),
                    if (current case final p?) ...[
                      if (p.routine case final r?) Text(r.summary),
                      if (p.training case final t?) ...[
                        Text('${t.outcome.label} · 实练 ${t.minutes} 分钟'),
                        if (t.note.isNotEmpty) Text(t.note),
                      ] else
                        const Text('尚未登记'),
                      if (p.day.compareTo(planDay(widget.entry.now())) <= 0)
                        FilledButton(
                          onPressed: beginLog,
                          child: Text(p.training == null ? '登记实练' : '更正实练'),
                        ),
                    ],
                    if (current?.training == null &&
                        !view.isBefore(DateUtils.dateOnly(widget.entry.now())))
                      FilledButton(
                        onPressed: edit,
                        child: Text(current == null ? '手动安排一天' : '修改或改期'),
                      ),
                    for (final d in (decodePlans(raw).keys.toList()..sort()))
                      if (d != planDay(view))
                        TextButton(
                          onPressed: () => setState(() {
                            view = DateTime.parse(d);
                            message = null;
                          }),
                          child: Text('查看 $d 的计划'),
                        ),
                  ],
                ],
              ],
              if (busy) const LinearProgressIndicator(),
              if (message != null) Text(message!, semanticsLabel: message),
            ],
          ),
        ),
      ),
    ),
  );
}
