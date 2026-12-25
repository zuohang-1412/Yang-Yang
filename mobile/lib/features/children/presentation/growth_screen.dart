import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';
import 'measurement_dialog.dart';
import 'review_screen_state.dart';

class GrowthScreen extends ConsumerStatefulWidget {
  const GrowthScreen({super.key});
  @override
  ConsumerState<GrowthScreen> createState() => _GrowthState();
}

class _GrowthState extends ReviewScreenState<GrowthScreen, GrowthList> {
  String? home;
  final revision = IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(changed);
  }

  void changed() {
    pending.clear();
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
  String get submitError => '代管权可能已变化或网络中断。请刷新核对，未自动重发。离页后请按实测时间和数值查原记录。';
  @override
  Future<GrowthList> readLatest() async {
    final result = await ref
        .read(identityProvider)
        .authenticated((api, t) => api.myGrowth(t));
    pending.removeWhere(
      (ticket, _) => !result.items.any((c) => c.ticket == ticket),
    );
    return result;
  }

  static const amounts = {'vaccine': 1, 'secondVaccine': 1};
  static const labels = {
    'walk': '散步',
    'read': '共读',
    'vaccine': '疫苗 A 第 1 剂',
    'secondVaccine': '疫苗 B 第 1 剂',
  };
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
    DateTime instant(GrowthRecord r) => DateTime.parse(
      r.activity == 'measurement' ? r.fact.split(' ').first : r.createdAt,
    );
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
        content: Text(
          '${card.family} · ${card.child}\n${row.fact} · ${DateTime.parse(row.createdAt).toLocal()}\n接收家庭：${target.family}\n仅代管人 ${target.viewer} 可查看。其他记录、相册、账本和日程不随附。',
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
                GrowthInput(
                  ticket: card.ticket,
                  activity: switch (activity) {
                    'secondVaccine' => 'vaccine',
                    _ => activity,
                  },
                  vaccine: switch (activity) {
                    'vaccine' => 1,
                    'secondVaccine' => 2,
                    _ => 0,
                  },
                  amount: amounts[activity] ?? 0,
                ),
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
    final selected = homes.length == 1 ? homes.keys.single : home;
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
              '请选择要记录的孩子。疫苗使用示例数据，仅能逐条分享自己记录的内容。',
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            if (busy) const LinearProgressIndicator(),
            if (message != null) Text(message!),
            if (data != null) ...[
              if (data.items.isEmpty) const Text('暂无可代记的孩子'),
              if (homes.length > 1) ...[
                const Text('选择要查看的家庭'),
                Wrap(
                  children: [
                    for (final h in homes.entries)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () async {
                                setState(() => home = h.key);
                                await refresh();
                              },
                        child: Text('${h.value} · ${h.key.substring(0, 6)}'),
                      ),
                  ],
                ),
              ],
              for (final c in data.items.where((c) => c.home == selected))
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
                        Wrap(
                          spacing: 8,
                          children: [
                            if (pending[c.ticket] case final input?)
                              OutlinedButton(
                                onPressed: busy ? null : () => send(input),
                                child: Text(
                                  '重试原笔 ${input.measured} · ${input.cm.isEmpty ? "未记录" : "${input.cm} cm"} · ${input.kg.isEmpty ? "未记录" : "${input.kg} kg"}',
                                ),
                              )
                            else
                              FilledButton(
                                onPressed: busy ? null : () => measure(c),
                                child: const Text('登记身高体重'),
                              ),
                            for (final e in labels.entries)
                              OutlinedButton(
                                onPressed: () => record(c, e.key),
                                child: Text(e.value),
                              ),
                          ],
                        ),
                        if (c.entries.any((r) => r.activity == 'measurement'))
                          const Text('测量趋势 · 按实测时间从新到旧，逐笔列出'),
                        for (final r in ordered(c)) ...[
                          if (r.incoming) const Text('另一家共享 · 仅查看'),
                          Text(
                            r.activity == 'measurement'
                                ? r.fact
                                : '${DateTime.parse(r.createdAt).toLocal().toString().substring(0, 19)}  ${r.fact.isEmpty ? labels[r.activity] : r.fact}',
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
