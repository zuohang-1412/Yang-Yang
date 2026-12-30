part of 'shopping.dart';

class _ReviewPanel extends StatefulWidget {
  const _ReviewPanel(this.parent, {super.key});
  final _ExercisePanel parent;
  @override
  State<_ReviewPanel> createState() => _ReviewState();
}

class _ReviewState extends State<_ReviewPanel> with WidgetsBindingObserver {
  static const goals = ['力量训练', '耐力训练', '柔韧训练'];
  final peer = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  String get owner => widget.parent.owner;
  IdentityRepository get repo => widget.parent.repo;
  String kind = '全部类型', day = '', message = '';
  bool busy = false, locked = false, family = false, ready = false;
  Map<String, dynamic> prefs = {};
  Map<String, dynamic>? retry;
  List<(String, Map)> logs = [];
  bool plansAvailable = false;
  List<SystemSample> samples = [];
  bool active() =>
      mounted &&
      !locked &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    run();
  }

  void lock() {
    if (mounted) {
      setState(() {
        locked = true;
        peer.clear();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    peer.dispose();
    super.dispose();
  }

  Future<void> run({
    Map<String, dynamic>? change,
    int? seconds,
    bool revoke = false,
    bool receive = false,
    bool habits = false,
  }) async {
    if (busy || !active()) return;
    setState(() {
      busy = true;
      message = '';
    });
    final id = peer.text.trim();
    try {
      if (!await widget.parent.verify() || !active()) return lock();
      if (receive || seconds != null || revoke) {
        final result = await repo.sharedDuration(
          owner,
          id,
          seconds: seconds,
          revoke: revoke,
        );
        if (active()) {
          message = receive
              ? (result == null ? '暂无共享时长' : '家人 $id · $result 秒')
              : revoke
              ? '时长共享已撤销'
              : '已仅共享 $seconds 秒';
        }
        return;
      }
      if (habits) {
        final data = await repo.privateDay(owner, day);
        if (active()) {
          message = '习惯手记 · $day · ${data['运动实际'] ?? '未填'} 分钟（单列，不累加）';
        }
        return;
      }
      ready = false;
      samples = [];
      if (change != null) {
        retry = {...prefs, ...change, 'revision': (prefs['revision'] ?? 0) + 1};
      }
      prefs = await exercise(
        owner,
        '个人运动回顾',
        widget.parent.verify,
        next: retry,
      );
      retry = null;
      if (!active()) return;
      logs = [];
      for (final goal in goals) {
        final data = await exercise(owner, goal, widget.parent.verify);
        if (!active()) return;
        for (final row in data['history'] ?? []) {
          logs.add((goal, row as Map));
        }
      }

      plansAvailable = false;
      try {
        final plans = decodePlans(await repo.dailyPlans(owner));
        if (!active()) return;
        for (final p in plans.values) {
          final t = p.training;
          if (t == null || t.outcome == Outcome.skipped) continue;
          logs.add((
            p.activity,
            {
              'at': p.day,
              'source': t.note,
              'outcome': t.outcome.label,
              'seconds': t.minutes * 60,
            },
          ));
        }
        plansAvailable = true;
      } catch (_) {
        // 成人资格不可验证时不显示日计划，仍允许查看本人打卡。
      }
      if (!active()) return;
      logs.sort((a, b) => (b.$2['at'] as String).compareTo(a.$2['at']));
      if (prefs['allow'] == true) {
        final raw = await repo.systemSamples(owner, revision, active);
        samples = [
          for (final row in jsonDecode(raw))
            if (['步数', '运动距离'].contains(row['category']))
              SystemSample.from(row),
        ];
      }
      ready = true;
    } catch (_) {
      message = '操作未确认，请核对账号、家人 ID 或网络后重试';
    } finally {
      if (active()) setState(() => busy = false);
    }
  }

  Widget action(String label, VoidCallback f) =>
      TextButton(onPressed: busy ? null : f, child: Text(label));
  bool matches(String type, String date) =>
      (kind == '全部类型' || kind == type) && (day.isEmpty || date.startsWith(day));
  bool intersects(Map row, DateTime time) => row.containsKey('outcome')
      ? planDay(time) == row['at']
      : overlapsTraining(row, time);

  bool matchesLog(String goal, Map row) {
    if (matches(goal, row['at'])) return true;
    if (kind != '全部类型' && kind != goal) return false;
    if (row['firstAt'] == null || row['endedAt'] == null) return false;
    final start = DateTime.fromMillisecondsSinceEpoch(row['firstAt']);
    final end = DateTime.fromMillisecondsSinceEpoch(row['endedAt']);
    return day.compareTo(planDay(start)) >= 0 &&
        day.compareTo(planDay(end)) <= 0;
  }

  bool visible(SystemSample s) {
    final time = DateTime.fromMillisecondsSinceEpoch(s.time);
    return matches(s.category, time.toString()) ||
        logs.any(
          (entry) =>
              matchesLog(entry.$1, entry.$2) && intersects(entry.$2, time),
        );
  }

  (String, List<String>) reviewKey(SystemSample s) {
    final time = DateTime.fromMillisecondsSinceEpoch(s.time);
    final collisions = [
      for (final (goal, row) in logs)
        if (intersects(row, time)) '$goal ${row['at']} ${row['seconds']}秒',
    ];
    final bounds = [
      for (final (_, row) in logs)
        if (intersects(row, time)) [row['firstAt'], row['endedAt']],
    ];
    final key = sha256
        .convert(utf8.encode(jsonEncode([s.json, collisions, bounds])))
        .toString();
    return (key, collisions);
  }

  bool pending(Map row) => samples.any(
    (s) =>
        intersects(row, DateTime.fromMillisecondsSinceEpoch(s.time)) &&
        prefs['checks']?[reviewKey(s).$1] == null,
  );

  Widget sample(SystemSample s) {
    final time = DateTime.fromMillisecondsSinceEpoch(s.time);
    final (key, collisions) = reviewKey(s);
    final decision = prefs['checks']?[key];
    void choose(String value) => run(
      change: {
        'checks': {...?prefs['checks'] as Map?, key: value},
      },
    );
    return Column(
      children: [
        Text('${s.source} · $time · ${s.category} ${s.value} ${s.unit}'),
        if (collisions.isNotEmpty) ...[
          Text('${decision ?? "重叠待核对"} · ${collisions.join("、")}'),
          Wrap(
            children: [
              action('标记为同一次', () => choose('已关联，不重复计算')),
              action('保留为独立记录', () => choose('已核对为独立记录')),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (locked) return const Text('回顾已锁定，请收起后重新打开');
    final allowed = prefs['allow'] == true;
    return Column(
      children: [
        if (busy) const LinearProgressIndicator(),
        if (message.isNotEmpty) Text(message),
        if (!ready) ...[
          action('重试回顾', () => run()),
          if (allowed && retry == null)
            action('撤销摘要授权', () => run(change: {'allow': false, 'checks': {}})),
        ] else ...[
          Wrap(
            children: [
              for (final name in ['本人', '家人'])
                ChoiceChip(
                  label: Text(name),
                  selected: family == (name == '家人'),
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                          family = name == '家人';
                          message = '';
                        }),
                ),
            ],
          ),
          TextField(
            controller: peer,
            enabled: !busy,
            decoration: const InputDecoration(labelText: '回顾家人 ID'),
            onChanged: (_) => setState(() => message = ''),
          ),
          if (family)
            action('查看家人时长', () => run(receive: true))
          else ...[
            Text('本人 · $owner · 仅本机。家人仅可查看最后共享的秒数。'),
            action('撤销时长共享', () => run(revoke: true)),
            Wrap(
              children: [
                for (final name in {
                  '全部类型',
                  ...goals,
                  ...DailyPlan.activities,
                  '组合训练',
                  '步数',
                  '运动距离',
                })
                  ChoiceChip(
                    label: Text(name),
                    selected: name == kind,
                    onSelected: busy
                        ? null
                        : (_) => setState(() {
                            kind = name;
                            message = '';
                          }),
                  ),
              ],
            ),
            Wrap(
              children: [
                action(day.isEmpty ? '选择日期' : day, () async {
                  final date = await showDatePicker(
                    context: context,
                    firstDate: DateTime(1900),
                    lastDate: DateTime.now(),
                    initialDate: day.isEmpty
                        ? DateTime.now()
                        : DateTime.parse(day),
                  );
                  if (active() && date != null) {
                    setState(() {
                      day = date.toString().substring(0, 10);
                      message = '';
                    });
                  }
                }),
                action(
                  '今天回顾',
                  () => setState(() {
                    day = DateTime.now().toString().substring(0, 10);
                    message = '';
                  }),
                ),
                action(
                  '全部日期',
                  () => setState(() {
                    day = '';
                    message = '';
                  }),
                ),
              ],
            ),
            if (day.isNotEmpty && kind == '全部类型')
              action('查看当日运动习惯', () => run(habits: true)),
            const Text(
              '仅授权本回顾读取本人已保存的步数与距离。撤销清除核对结果，不改变系统权限。时间点不折算时长。暂停期间也提示核对。旧打卡缺起点，结束分钟及此前的摘要均提示核对。',
            ),
            action(
              allowed ? '撤销摘要授权' : '允许读取本人摘要',
              () => run(change: {'allow': !allowed, 'checks': {}}),
            ),
            Text(plansAvailable ? '日计划实练仅有日期，同日摘要需核对。' : '未能核实日计划资格，未纳入实练。'),
            for (final s in samples)
              if (visible(s)) sample(s),
            for (final (goal, row) in logs)
              if (matchesLog(goal, row)) ...[
                if (row.containsKey('outcome'))
                  Text(
                    '日计划实练 · $goal · ${row['at']} · ${row['outcome']} · ${row['seconds']} 秒 · ${row['source']}',
                  )
                else
                  Text(
                    '打卡手记 · $goal · ${row['at']} · ${row['seconds']} 秒\n${row['source'] ?? ''} · ${row['route'] ?? ''} · ${row['steps'] ?? '—'} 步 · 心率 ${row['pulse'] ?? ''}',
                  ),
                if (pending(row))
                  const Text('请先核对重叠摘要')
                else if (row['seconds'] > 0)
                  action('只分享时长', () => run(seconds: row['seconds'])),
              ],
          ],
        ],
      ],
    );
  }
}
