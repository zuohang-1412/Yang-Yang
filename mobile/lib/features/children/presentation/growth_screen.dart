import 'measurement_age.dart';

import 'package:uuid/uuid.dart';
import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';
import 'clinic.dart';
import 'teeth.dart';
import 'measurement_dialog.dart';
import 'vaccination_dialog.dart';
import 'growth_trend.dart';
import 'growth_reference.dart';
import 'review_screen_state.dart';

class GrowthScreen extends ConsumerStatefulWidget {
  const GrowthScreen({super.key, this.readingTarget});
  final String? readingTarget;
  @override
  ConsumerState<GrowthScreen> createState() => _GrowthState();
}

class _GrowthState extends ReviewScreenState<GrowthScreen, GrowthList> {
  String? home, childTicket;
  bool trend = false;
  final revision = IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(changed);
  }

  void changed() {
    pending.clear();
    vaccinations.clear();
    if (mounted) didChangeAppLifecycleState(AppLifecycleState.inactive);
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(changed);
    super.dispose();
  }

  @override
  String get readError => '无法核对代管权，请联网刷新。';
  @override
  String get submitError => '代管权可能已变化或网络中断。请刷新核对，未自动重发。离页后请按凭证或实测值查原记录。';
  @override
  Future<GrowthList> readLatest() async {
    final result = await ref
        .read(identityProvider)
        .authenticated((api, t) => api.myGrowth(t));
    final target = widget.readingTarget;
    if (target == null) return result;
    return GrowthList(
      items: result.items.where((c) => c.readingTarget == target).toList(),
    );
  }

  @override
  void onLatest(GrowthList result) {
    final homes = result.items.map((c) => c.home).toSet();
    if (home == null && homes.length == 1) home = homes.single;
    final cards = result.items.where((c) => c.home == home);
    if (childTicket == null && cards.length == 1) {
      childTicket = cards.single.ticket;
    }
    if (!cards.any((c) => c.ticket == childTicket)) trend = false;
    vaccinations.removeWhere(
      (ticket, _) => !result.items.any((c) => c.ticket == ticket),
    );
    pending.removeWhere(
      (ticket, _) => !result.items.any((c) => c.ticket == ticket),
    );
  }

  final vaccinations = <String, VaccinationInput>{};
  static const labels = {'walk': '散步', 'read': '共读'};

  Future<void> teeth(GrowthCard c, {bool change = false}) async {
    late ToothInput input;
    if (!await confirm(
      (_) => TeethDialog(c, (v) => input = v, change: change),
    )) {
      return;
    }
    if (change &&
        !await confirm(
          (context) => AlertDialog(
            title: const Text('核对换牙记录'),
            content: Text(
              '${c.child} · ${toothName(input.position)}\n${input.event == "loss" ? "乳牙脱落" : "恒牙萌出"} ${input.day}\n保存后无法修改日期或牙位。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认保存'),
              ),
            ],
          ),
        )) {
      return;
    }
    await refresh(
      submit: () async {
        try {
          await ref
              .read(identityProvider)
              .authenticated((api, t) => api.saveTooth(input, t));
          if (change) return '已保存换牙，请在乳牙图核对';
          return '已保存长牙，请在乳牙图核对';
        } on ApiFailure catch (e) {
          if (e.code == 'growth_unavailable') return '牙位或权限已变化，请重开核对';
          if (e.code == 'network') return '未收到回执，请重开乳牙图核对后再操作';
          rethrow;
        }
      },
    );
  }

  Future<void> clinic(GrowthCard c, {bool cancel = false}) async {
    var day = '';
    if (!await confirm(
      (_) => ClinicDialog(c.child, c.clinicDay, cancel, (v) => day = v),
    )) {
      return;
    }
    final input = ClinicInput(
      ticket: c.ticket,
      revision: c.clinicRevision,
      day: day,
      requestId: const Uuid().v4(),
    );
    await refresh(
      submit: () async {
        await ref
            .read(identityProvider)
            .authenticated((api, t) => api.changeClinic(input, t));
        return '已更新，请按当前门诊约定核对。';
      },
    );
  }

  Future<void> vaccinate(GrowthCard card) async {
    var input = vaccinations[card.ticket];
    if (input == null) {
      if (!await confirm(
        (_) => VaccinationDialog(card, (value) => input = value),
      )) {
        return;
      }
      vaccinations[card.ticket] = input!;
    }
    String previous = '';
    await refresh(
      submit: () async {
        try {
          final result = await ref
              .read(identityProvider)
              .authenticated((api, t) => api.recordVaccination(input!, t));
          previous = result.previous;
        } on ApiFailure catch (failure) {
          if (failure.code != 'invalid_vaccination') rethrow;
          vaccinations.remove(card.ticket);
          return '未登记，请核对日期、项目和机构后重新填写';
        }
        vaccinations.remove(card.ticket);
        return previous.isEmpty ? '已登记接种' : '已有记录，未新增';
      },
    );
    if (!mounted || previous.isEmpty || childTicket != card.ticket) return;
    final latest = details?.items
        .where((c) => c.ticket == card.ticket)
        .firstOrNull;
    if (latest == null) return;
    final visible = previous
        .split('\n')
        .where(
          (fact) => latest.entries.any(
            (r) => r.activity == 'vaccine' && r.fact == fact,
          ),
        );
    if (visible.isEmpty) return;
    await confirm(
      (context) => AlertDialog(
        title: const Text('已有接种记录'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${card.child} · 同项目同剂次，未新增'),
              for (final fact in visible) Text(fact),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  final pending = <String, MeasurementInput>{};

  Future<void> measure(GrowthCard card) async {
    late MeasurementInput input;
    if (!await confirm((_) => MeasurementDialog(card, (v) => input = v))) {
      return;
    }
    pending[input.ticket] = input;
    await send(input);
  }

  Future<void> send(MeasurementInput input) => refresh(
    submit: () async {
      await ref
          .read(identityProvider)
          .authenticated((api, t) => api.measureGrowth(input, t));
      pending.remove(input.ticket);
      return '已登记测量';
    },
  );

  List<GrowthRecord> ordered(GrowthCard c) {
    DateTime instant(GrowthRecord r) =>
        DateTime.parse(isMeasured(r) ? r.fact.split(' ').first : r.createdAt);
    return [...c.entries]..sort((a, b) => instant(b).compareTo(instant(a)));
  }

  Future<void> share(
    GrowthCard card,
    GrowthRecord row,
    GrowthTarget target,
  ) async {
    final stop = target.active;
    if (!await confirm(
      (context) => AlertDialog(
        title: Text(stop ? '停止共享这条记录？' : '预览这条共享记录'),
        scrollable: true,
        content: Text(
          '${card.family} · ${card.child}\n${row.fact} · 登记时间 ${DateTime.parse(row.createdAt).toLocal()}\n接收家庭：${target.family}\n仅代管人 ${target.viewer} 可查看。其他记录、相册、账本和日程不随附。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(stop ? '确认停止' : '确认共享'),
          ),
        ],
      ),
    )) {
      return;
    }
    await refresh(
      submit: () async {
        await ref
            .read(identityProvider)
            .authenticated(
              (api, t) => api.shareGrowth(
                GrowthDecision(
                  ticket: target.ticket,
                  action: stop ? 'stop' : 'share',
                ),
                t,
              ),
            );
        return stop ? '已停止共享' : '已共享这一条';
      },
    );
  }

  Future<void> reading(GrowthCard card) async {
    var quote = '';
    var selected = false;
    var finished = false;
    if (!await confirm(
      (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text(selected ? '猜猜下一页' : '亲子共读'),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${card.family} · ${card.child}'),
              if (!selected)
                OutlinedButton(
                  onPressed: () => update(() => selected = true),
                  child: const Text('猜猜下一页'),
                )
              else ...[
                const Text('材料：一本孩子喜欢的绘本'),
                const Text('一起读到有趣的地方，先别翻页，问问孩子：'),
                const Text('你猜下一页会发生什么？'),
                if (finished) ...[
                  TextField(
                    maxLength: 40,
                    onChanged: (value) => quote = value,
                    decoration: InputDecoration(
                      labelText: '${card.child}的原话（选填）',
                    ),
                  ),
                  Text('由我记录，本家可见：${card.viewers}。保存后不能修改。'),
                ],
              ],
              const Text('跳过不记活动，也不扣分。'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('跳过'),
            ),
            if (selected && !finished)
              FilledButton(
                onPressed: () => update(() => finished = true),
                child: const Text('共读结束'),
              ),
            if (finished)
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('保存这次共读'),
              ),
          ],
        ),
      ),
    )) {
      return;
    }
    final input = ReadingInput(
      ticket: card.ticket,
      requestId: const Uuid().v4(),
      quote: quote.trim(),
    );
    await refresh(
      submit: () async {
        try {
          await ref
              .read(identityProvider)
              .authenticated((api, t) => api.finishReading(input, t));
          return '已记录这次共读';
        } on ApiFailure catch (e) {
          if (e.code == 'growth_unavailable') return '代管权已变化，未记录共读';
          return '未确认保存结果，请刷新核对历史记录再操作';
        }
      },
    );
  }

  Future<void> record(GrowthCard card, String activity) async {
    if (!await confirm(
      (context) => AlertDialog(
        title: Text('记录${labels[activity]}？'),
        content: Text(
          '${card.family} · ${card.child}\n当前本家可见并可代记：${card.viewers}。不提供修改或下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认记录'),
          ),
        ],
      ),
    )) {
      return;
    }
    await refresh(
      submit: () async {
        await ref
            .read(identityProvider)
            .authenticated(
              (api, t) => api.addGrowth(
                GrowthInput(ticket: card.ticket, activity: activity),
                t,
              ),
            );
        return '已记录';
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (revision != IdentityRepository.sessionRevision.value) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('账号已变化，请重新进入')),
      );
    }
    final data = details;
    final homes = {
      for (final c in data?.items ?? <GrowthCard>[])
        c.home: c.family.split(' · ').first,
    };
    final selected = home;
    final cards =
        data?.items.where((c) => c.home == selected).toList() ?? <GrowthCard>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('本家成长代记'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Note(
              Icons.auto_stories_outlined,
              '请选择要记录的孩子。仅能逐条分享自己记录的内容。',
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            if (busy) const LinearProgressIndicator(),
            if (message != null) Text(message!),
            if (data != null) ...[
              if (data.items.isEmpty) const Text('暂无可代记的孩子'),
              if (homes.length > 1 ||
                  !homes.containsKey(home) && homes.isNotEmpty) ...[
                const Text('选择要查看的家庭'),
                Wrap(
                  children: [
                    for (final h in homes.entries)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () async {
                                setState(() {
                                  home = h.key;
                                  childTicket = null;
                                  trend = false;
                                });
                                await refresh();
                              },
                        child: Text('${h.value} · ${h.key.substring(0, 6)}'),
                      ),
                  ],
                ),
              ],
              if (cards.length > 1 ||
                  cards.isNotEmpty && cards.single.ticket != childTicket)
                Wrap(
                  children: [
                    for (final c in cards)
                      TextButton(
                        onPressed: () async {
                          setState(() {
                            childTicket = c.ticket;
                            trend = false;
                          });
                          await refresh();
                        },
                        child: Text(
                          cards.where((x) => x.child == c.child).length > 1
                              ? '${c.child} · ${c.family.split(" · ").last}'
                              : c.child,
                        ),
                      ),
                  ],
                ),
              for (final c in cards.where((c) => c.ticket == childTicket))
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.family),
                        Text(
                          '${c.child} · ${c.shared ? "跨家统一代管" : "代管中"}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        if (c.clinicDay.isNotEmpty) ClinicReminder(c.clinicDay),
                        Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed: busy ? null : () => teeth(c),
                              child: const Text('记长牙'),
                            ),
                            OutlinedButton(
                              onPressed: busy
                                  ? null
                                  : () => teeth(c, change: true),
                              child: const Text('记换牙'),
                            ),
                            OutlinedButton(
                              onPressed: busy ? null : () => clinic(c),
                              child: Text(c.clinicDay.isEmpty ? '记门诊约定' : '改期'),
                            ),
                            if (c.clinicDay.isNotEmpty)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => clinic(c, cancel: true),
                                child: const Text('取消提醒'),
                              ),
                            if (pending[c.ticket] case final input?)
                              OutlinedButton(
                                onPressed: busy ? null : () => send(input),
                                child: Text(
                                  '重试原笔 ${input.headCm.isEmpty ? '' : '头围 ${input.headCm} cm'} ${input.observation} ${input.measured} · ${input.cm.isEmpty ? "未记录" : "${input.cm} cm"} · ${input.kg.isEmpty ? "未记录" : "${input.kg} kg"}',
                                ),
                              )
                            else
                              FilledButton(
                                onPressed: busy ? null : () => measure(c),
                                child: const Text('登记身高体重'),
                              ),
                            OutlinedButton(
                              onPressed: busy ? null : () => vaccinate(c),
                              child: Text(
                                vaccinations.containsKey(c.ticket)
                                    ? '重试接种登记'
                                    : '登记疫苗接种',
                              ),
                            ),
                            FilledButton.tonal(
                              onPressed: () => reading(c),
                              child: const Text('亲子共读'),
                            ),
                            for (final e in labels.entries)
                              OutlinedButton(
                                onPressed: () => record(c, e.key),
                                child: Text(
                                  e.key == 'read' ? '快速记共读' : e.value,
                                ),
                              ),
                          ],
                        ),
                        TextButton(
                          onPressed: () async {
                            setState(() => trend = !trend);
                            if (trend) await refresh();
                          },
                          child: Text(trend ? '收起测量变化' : '回看测量变化'),
                        ),
                        const Text("登记身高体重也可单记头围、发育观察。点实测圆点对照 WHO 曲线。"),
                        if (trend)
                          GrowthTrend(
                            c.entries,
                            (r) => confirm(
                              (context) => AlertDialog(
                                title: Text('${c.child} · 实测原记录'),
                                content: SingleChildScrollView(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '${r.fact}\n记录人：${r.incoming || r.recorder.isEmpty ? "不可见" : r.recorder}\n登记时间：${r.createdAt}',
                                      ),
                                      MeasurementAge(measurementDay(r.fact)),
                                      GrowthReference(r.fact),
                                    ],
                                  ),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: const Text('关闭'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const Text('历史记录'),
                        for (final r in ordered(c)) ...[
                          if (r.incoming) const Text('另一家共享 · 仅查看'),
                          Text(
                            isMeasured(r)
                                ? r.fact
                                : '登记时间：${DateTime.parse(r.createdAt).toLocal().toString().substring(0, 19)}  ${r.fact.isEmpty ? labels[r.activity] : r.fact}',
                          ),
                          if (r.activity == 'read' && r.fact.isNotEmpty)
                            Text(
                              '${r.fact.contains("孩子说「") ? "说话人" : "参与孩子"}：${c.child} · 记录人：${r.recorder.isEmpty ? "不可见" : r.recorder}',
                            ),
                          for (final target in r.targets)
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => share(c, r, target),
                              child: Text(
                                target.active
                                    ? '停止共享给 ${target.viewer}'
                                    : '预览共享给 ${target.family} · ${target.viewer}',
                              ),
                            ),
                        ],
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
