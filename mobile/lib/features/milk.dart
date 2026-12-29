part of 'feeding.dart';

class _MilkPanel extends StatefulWidget {
  const _MilkPanel(this.page);
  final _FeedingState page;
  @override
  State<_MilkPanel> createState() => _MilkState();
}

class _MilkState extends State<_MilkPanel> {
  _FeedingState get page => widget.page;
  FeedingPage get feed => page.widget;
  bool get live => mounted && page.live && page.history != null;
  bool get writable => feed.write && !page.denied;
  final left = TextEditingController(), right = TextEditingController();
  List<MilkEntry>? rows;
  String? raw;
  Map<String, dynamic>? draft;
  bool busy = false, pump = false, remind = false;
  String error = '';
  Timer? tick;
  int get now => DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (live && draft?['since'] != null) setState(() {});
    });
    run(load);
  }

  @override
  void dispose() {
    page.timerEntry.clear();
    tick?.cancel();
    left.dispose();
    right.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (!live || busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await action();
    } catch (e) {
      page.timerEntry.clear();
      if (!live) return;
      final code = e is ApiFailure ? e.code : '';
      if (code == 'milk_unavailable' || code == 'care_time') {
        error = code == 'care_time' ? '请核对时间和授权时段' : '该批可用量不足或不可见，取消后刷新核对';
        draft = {...draft!, 'rejected': true};
      } else if (code == 'network') {
        error = draft?['order'] != null ? '回执未确认' : '网络不可用，请联网重试';
        rows = null;
      } else {
        page.close();
      }
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  Future<void> load() async {
    final data = await feed.repo.authenticated(
      (api, t) => api.milkHistory(FeedScope(target: feed.target), t),
    );
    if (!live) return;
    final saved = writable
        ? await feed.repo.milkDraft(feed.target, page.revision, () => live)
        : null;
    if (!live) return;
    raw = saved;
    draft = saved == null ? null : jsonDecode(saved);
    rows = data.items;
    left.clear();
    right.clear();
  }

  Future<void> save(Map<String, dynamic>? next) async {
    if (next?["since"] == null) page.timerEntry.clear();
    final encoded = next == null ? null : jsonEncode(next);
    await feed.repo.milkDraft(
      feed.target,
      page.revision,
      () => live,
      expected: raw,
      replace: encoded ?? '',
    );
    if (!live) return;
    raw = encoded;
    draft = next;
  }

  void start(String side) => run(() async {
    final time = now;
    await save({
      'id': const Uuid().v4(),
      'start': time,
      'since': time,
      'side': side,
      'kind': pump ? '吸奶' : '亲喂',
      '左': 0,
      '右': 0,
      'remind': remind,
    });
  });
  void advance(bool end) => run(() async {
    if (draft?["since"] == null) return;
    final d = {...draft!};
    final time = now;
    final side = d['side'];
    final int elapsed = time - (d['since'] as int);
    if (elapsed < 0 || time - d['start'] > 86400000) {
      error = '请核对设备时间，单次最多计时一天';
      return;
    }
    d[side] += elapsed;
    if (end) {
      if (d['左'] < 1000 && d['右'] < 1000) {
        error = '至少一侧须满一秒';
        return;
      }
      d.remove('since');
    } else {
      d['side'] = side == '左' ? '右' : '左';
      d['since'] = time;
    }
    await save(d);
  });

  Future<void> submit() async {
    final d = draft!;
    if (d['order'] == null) {
      final take = d['kind'] == '取用';
      int amount(String s) => s.isEmpty ? 0 : int.tryParse(s) ?? -1;
      final a = amount(left.text), b = amount(right.text);
      if (a < 0 ||
          b < 0 ||
          b > 10000 ||
          a > (take ? 20000 : 10000) ||
          (take && a == 0)) {
        error = '请核对整毫升数，每侧最多 10000，取用量须大于零';
        return;
      }
      final int l = d['左'] ?? 0, r = d['右'] ?? 0;
      final order = MilkRequest(
        target: feed.target,
        occurred: DateTime.fromMillisecondsSinceEpoch(d['start'])
            .toUtc()
            .toIso8601String(),
        kind: d['kind'],
        lastSide: d['side'] ?? '',
        leftSeconds: l ~/ 1000,
        rightSeconds: r ~/ 1000,
        leftMl: take ? 0 : a,
        rightMl: b,
        batch: d['batch'] ?? '',
        used: take ? a : 0,
        requestId: d['id'],
      );
      await save({...d, 'order': order.toJson()});
    }
    if (!live) return;
    final order = MilkRequest.fromJson(draft!['order']);
    final result = await feed.repo.authenticated(
      (api, t) => api.milkRecord(order, t),
    );
    if (!live) return;
    await save(null);
    if (!live) return;
    rows = result.items;
    left.clear();
    right.clear();
    pump = false;
  }

  String stamp(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toString().split('.').first;
  String duration(int seconds) => '${seconds ~/ 60}分${seconds % 60}秒';
  Widget button(String text, VoidCallback action) => FilledButton(
    onPressed: busy ? null : action,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Text(text),
    ),
  );
  Widget input(String title, TextEditingController c) => TextField(
    controller: c,
    enabled: !busy,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: title),
  );
  @override
  Widget build(BuildContext context) {
    final d = draft;
    final running = d?['since'] != null;
    final side = d?['side'];
    final int elapsed = running ? now - (d!['since'] as int) : 0;
    final other = side == '左' ? '右' : '左';
    final take = d?['kind'] == '取用';
    final feeds = rows?.where((e) => e.kind == '亲喂') ?? <MilkEntry>[];
    final last = feeds.firstOrNull;
    return Theme(
      data: ThemeData.dark(),
      child: Scaffold(
        appBar: AppBar(
          title: Text(feed.label),
          leading: TextButton(
            onPressed: busy
                ? null
                : () => page.setState(() => page.timing = false),
            child: const Text('返回'),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (rows != null) ...[
                      Text(
                        '吸奶 ${rows!.where((e) => e.kind == "吸奶").length} 次 · 当前可见记录',
                      ),
                      if (last != null) Text('上次亲喂结束侧 · ${last.lastSide}侧'),
                      for (final r in rows!)
                        ListTile(
                          title: Text(
                            '${r.kind} · ${DateTime.parse(r.occurred).toLocal().toString().split(".").first}',
                          ),
                          subtitle: Text(
                            '${r.author} · ${r.kind == "取用" ? "批次 ${r.batch.substring(0, 8)} −${r.used} 毫升" : "左 ${duration(r.leftSeconds)} · 右 ${duration(r.rightSeconds)}"}${r.kind == "吸奶" ? "\n左 ${r.leftMl} · 右 ${r.rightMl} 毫升\n批次 ${r.id.substring(0, 8)} · 剩余 ${r.remaining} 毫升" : ""}',
                          ),
                          trailing: writable && d == null && r.remaining > 0
                              ? TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => run(
                                          () => save({
                                            'id': const Uuid().v4(),
                                            'start': now,
                                            'kind': '取用',
                                            'batch': r.id,
                                          }),
                                        ),
                                  child: const Text('取用这批'),
                                )
                              : null,
                        ),
                    ],
                  ],
                ),
              ),
              Flexible(
                fit: FlexFit.loose,
                flex: 3,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (error.isNotEmpty) Text(error),
                      if (rows == null) ...[
                        if (!busy) button('联网核对', () => run(load)),
                      ] else if (writable) ...[
                        if (d == null) ...[
                          Wrap(
                            spacing: 12,
                            children: [
                              for (final choice in ['亲喂', '吸奶'])
                                ChoiceChip(
                                  label: Text(choice),
                                  selected: pump == (choice == '吸奶'),
                                  onSelected: busy
                                      ? null
                                      : (_) => setState(
                                          () => pump = choice == '吸奶',
                                        ),
                                ),
                            ],
                          ),
                          SwitchListTile(
                            title: const Text('每侧满 10 分钟页内提醒'),
                            value: remind,
                            onChanged: (v) => setState(() => remind = v),
                          ),
                          Row(
                            children: [
                              for (final s in ['左', '右'])
                                Expanded(
                                  child: button('$s侧开始', () => start(s)),
                                ),
                            ],
                          ),
                        ] else ...[
                          Text(
                            '${d["kind"]} · ${stamp(d["start"])} · ${running ? "$side侧计时中" : "待确认"}',
                          ),
                          if (!take)
                            for (final s in ['左', '右'])
                              Text(
                                '$s侧 ${duration(((d[s] + (side == s ? elapsed : 0)) as int) ~/ 1000)}',
                              ),
                          if (running) ...[
                            if (d['remind'] && elapsed >= 600000)
                              const Text('已到提醒时间，可换边'),
                            button('换到$other侧', () => advance(false)),
                            button('结束计时', () => advance(true)),
                            if (d['kind'] == '亲喂') ...[
                              const Text('仅显示“计时中”，最长一分钟。设备支持待验证。'),
                              button(
                                page.timerEntry.choice == null
                                    ? '开启锁屏计时'
                                    : '关闭锁屏计时',
                                () => run(() async {
                                  if (page.timerEntry.choice != null) {
                                    page.timerEntry.clear();
                                    return;
                                  }
                                  final ok =
                                      Platform.isAndroid &&
                                      await page.timerEntry.enable(
                                        LockChoice.timer,
                                        () async {
                                          if (!live || !writable) return false;
                                          await feed.repo.authenticated(
                                            (a, t) => a.milkHistory(
                                              FeedScope(target: feed.target),
                                              t,
                                            ),
                                          );
                                          return live &&
                                              writable &&
                                              draft?['since'] != null;
                                        },
                                        until: feed.endsAt,
                                      );
                                  if (!ok) error = '当前无法显示，请回应用查看计时';
                                }),
                              ),
                            ],
                          ] else ...[
                            if (take) Text('批次 ${d["batch"].substring(0, 8)}'),
                            if (d['order'] == null) ...[
                              if (take) input('取用毫升', left),
                              if (d['kind'] == '吸奶') ...[
                                input('左侧入库毫升（可空）', left),
                                input('右侧入库毫升（可空）', right),
                              ],
                            ] else
                              Text(
                                '原单 · 左 ${d["order"]["leftMl"]} / 右 ${d["order"]["rightMl"]} / 取用 ${d["order"]["used"]} 毫升',
                              ),
                            const Text(
                              '确认后以本人署名同步，本家代管人和获准时段内的饮食照护人可见。取用只减库存。',
                            ),
                            if (d['rejected'] != true)
                              button(
                                d['order'] != null
                                    ? '原单重试'
                                    : take
                                    ? '确认取用'
                                    : '确认实记',
                                () => run(submit),
                              ),
                          ],
                          if (d['order'] == null || d['rejected'] == true)
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                      await save(null);
                                      await load();
                                    }),
                              child: const Text('放弃本次'),
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
