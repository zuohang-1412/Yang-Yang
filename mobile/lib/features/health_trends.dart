import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'diary_store.dart';
import 'plan.dart';
import 'system_sample.dart';
import 'health_trend_data.dart';

class HealthTrends extends StatefulWidget {
  const HealthTrends(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<HealthTrends> createState() => _HealthTrendsState();
}

class _HealthTrendsState extends State<HealthTrends>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  final date = TextEditingController(text: planDay(DateTime.now())),
      meal = TextEditingController(),
      draft = TextEditingController(),
      questions = TextEditingController();
  var period = Period(DateTime.now(), '周');
  var busy = false, locked = false, editing = false;
  String? loadedDay;
  String notice = '', raw = '{}';
  List<TrendFact> facts = [];
  bool live() => mounted && !locked;
  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void didUpdateWidget(HealthTrends old) {
    super.didUpdateWidget(old);
    if (old.owner != widget.owner || old.repo != widget.repo) lock();
  }

  void discard() {
    editing = false;
    draft.clear();
    questions.clear();
  }

  void lock() {
    if (!live()) return;
    setState(() {
      locked = true;
      discard();
      facts = [];
      raw = '{}';
      meal.clear();
      date.clear();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    for (final c in [date, meal, draft, questions]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> load({bool save = false, bool includeProfile = false}) async {
    if (!live() || busy) return;
    final repo = widget.repo, owner = widget.owner;
    Future<bool> verify() async =>
        live() && await repo.diaryOwner() == owner && live();
    final day = date.text.trim(), note = meal.text.trim();
    if (save) {
      if (jsonDecode(raw)[day] != null && loadedDay != day) {
        setState(() => notice = '已有实吃手记，请先读取当天饮食再修改');
        return;
      }
      final parsed = DateTime.tryParse('${day}T00:00Z');
      if (parsed == null ||
          parsed.year < 1 ||
          planDay(parsed) != day ||
          day.compareTo(planDay(DateTime.now())) > 0 ||
          note.isEmpty ||
          note.length > 500) {
        setState(() => notice = '请填写有效日期 YYYY-MM-DD 和当天实际饮食，不能晚于今天');
        return;
      }
    }
    setState(() {
      busy = true;
      notice = '';
      facts = [];
      discard();
    });
    try {
      final notes = await repo.mealNotes(
        owner,
        revision,
        live,
        expected: raw,
        next: save ? jsonEncode({...jsonDecode(raw) as Map, day: note}) : null,
      );
      final saved = await repo.systemSamples(owner, revision, live);
      final visits = await localVisits(owner, 'self', verify);
      if (!await verify() || visits.any((v) => v.author != owner)) {
        throw StateError('owner');
      }
      String? plans;
      final messages = <String>[];
      try {
        plans = await repo.dailyPlans(owner);
      } catch (_) {
        messages.add('本次未能核实运动权限，未计入训练。');
      }
      final profile = <TrendFact>[];
      if (includeProfile) {
        for (final kind in ['血压', '血糖', '心率', '视力', '体检']) {
          if (!await verify()) return lock();
          final result = await repo.authenticatedOwner(
            owner,
            (api, t) => api.healthProfile(
              HealthRequest(owner: owner, category: kind, action: '查看'),
              t,
            ),
          );
          if (result.until.isNotEmpty) throw StateError('scope');
          for (final e in {
            for (final row in result.items) row.id: row,
          }.values) {
            profile.add(
              TrendFact(
                DateTime.parse(e.recorded).toLocal().toString(),
                kind,
                e.value,
                e.unit,
                '登记 · ${e.source} · ${e.author}',
                '#${e.id}',
              ),
            );
          }
        }
        messages.add('本次含本人档案手记，按登记日列出。');
      }
      if (!await verify()) return lock();
      final all = trendFacts(
        DateTime.now(),
        [for (final row in jsonDecode(saved)) SystemSample.from(row)],
        visits,
        decodePlans(plans),
        Map<String, String>.from(jsonDecode(notes)),
        profile,
      );
      setState(() {
        facts = all;
        raw = notes;
        loadedDay = null;
        if (save) {
          meal.clear();
          period = Period(DateTime.parse(day), period.kind);
          messages.add('已核对当天饮食');
        }
        notice = messages.join('\n');
      });
    } catch (_) {
      if (live()) setState(() => notice = '记录未能核实，请返回重开并检查原记录');
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  void change(Period p) => setState(() {
    discard();
    period = p;
  });
  Widget field(String label, TextEditingController c, {int? limit}) =>
      TextField(
        controller: c,
        onChanged: c == date
            ? (_) {
                loadedDay = null;
              }
            : null,
        enabled: !busy,
        maxLines: null,
        maxLength: limit,
        enableSuggestions: false,
        autocorrect: false,
        decoration: InputDecoration(labelText: label),
      );
  Widget button(String text, VoidCallback action) =>
      OutlinedButton(onPressed: busy ? null : action, child: Text(text));
  @override
  Widget build(BuildContext context) {
    final report = TrendReport(period, facts);
    final today = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('整理健康趋势与就诊问题')),
      body: locked
          ? const Center(child: Text('已锁定，请返回重开'))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('本人 · ${widget.owner}'),
                  const Text(
                    '仅在本机整理已确认的系统记录、就医手记、实练和实际饮食。不会发送给模型。医疗判断请咨询专业医务人员。',
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final kind in ['周', '月', '年'])
                        ChoiceChip(
                          label: Text(kind),
                          selected: kind == period.kind,
                          onSelected: busy || editing
                              ? null
                              : (_) => change(Period(today, kind)),
                        ),
                    ],
                  ),
                  Text(
                    period.range,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (!editing) ...[
                    Wrap(
                      spacing: 8,
                      children: [
                        button(
                          '上一${period.kind}',
                          () => change(period.move(-1)),
                        ),
                        if (!period.contains(planDay(today)))
                          button(
                            '下一${period.kind}',
                            () => change(period.move(1)),
                          ),
                        button(
                          '回到本${period.kind}',
                          () => change(Period(today, period.kind)),
                        ),
                      ],
                    ),
                    const Text('可另从秧秧服务读取本人血压、血糖、心率、视力和体检手记。重新加载或保存饮食后需重新选择。'),
                    button('本次加入本人档案手记', () => load(includeProfile: true)),
                    button('重新加载本机记录', () => load()),
                  ],
                  if (notice.isNotEmpty) Text(notice),
                  if (busy)
                    const Text('正在核对记录…')
                  else ...[
                    if (report.rows.isEmpty)
                      const Text('本期暂无可汇总记录')
                    else
                      for (final group in report.groups.values) ...[
                        const Divider(),
                        Text(report.summary(group)),
                        if ([
                          '体重',
                          '身高',
                          '体温',
                          '黄疸测量',
                          '实练',
                          '步数',
                          '运动距离',
                        ].contains(group.first.kind))
                          _Bars(group),
                      ],
                    if (editing) ...[
                      const Text('报告摘要草稿 · 请核对原记录。仅本页保留，离开或切到后台即清空。'),
                      field('摘要', draft),
                      field('就诊问题', questions),
                      button('放弃草稿', () => setState(discard)),
                    ] else ...[
                      button(
                        report.rows.isEmpty ? '手动整理' : '生成摘要和就诊问题',
                        () => setState(() {
                          editing = true;
                          draft.text = report.rows.isEmpty ? '' : report.draft;
                          questions.text = report.questions;
                        }),
                      ),
                      const Divider(),
                      const Text('每天一份实吃手记。先读取当天内容再修改，保存会替换当天整份。'),
                      field('饮食日期 YYYY-MM-DD', date),
                      button(
                        '读取当天饮食',
                        () => setState(() {
                          loadedDay = date.text.trim();
                          meal.text = jsonDecode(raw)[loadedDay] ?? '';
                        }),
                      ),
                      field('实际吃了什么及分量', meal, limit: 500),
                      button('保存当天饮食', () => load(save: true)),
                    ],
                    if (report.rows.isNotEmpty)
                      const Text('逐条核对 · 同单位按时间排列，不合计不同设备的读数。'),
                    for (final f in report.rows)
                      ListTile(title: Text(f.detail)),
                  ],
                ],
              ),
            ),
    );
  }
}

class _Bars extends StatelessWidget {
  const _Bars(this.rows);
  final List<TrendFact> rows;
  @override
  Widget build(BuildContext context) {
    final values = rows.map((e) => double.parse(e.value)).toList();
    final peak = values.reduce((a, b) => a > b ? a : b);
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++)
          Row(
            children: [
              Text(rows[i].day),
              const SizedBox(width: 8),
              Expanded(
                child: LinearProgressIndicator(
                  value: peak == 0 ? 0 : values[i] / peak,
                ),
              ),
              const SizedBox(width: 8),
              Text('${rows[i].value} ${rows[i].unit}'),
            ],
          ),
      ],
    );
  }
}
