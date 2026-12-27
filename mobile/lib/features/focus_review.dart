part of 'diary.dart';

class _FocusReview extends StatefulWidget {
  const _FocusReview(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_FocusReview> createState() => _FocusReviewState();
}

class _FocusReviewState extends State<_FocusReview>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final goal = TextEditingController();
  final watch = Stopwatch();
  int epoch = 0;
  String category = '阅读';
  String message = '';
  Timer? tick;
  FocusBoard? board;
  FocusItem? selected;
  WorkReader? recipient;
  FocusAction? retry;
  bool busy = false;
  bool get current =>
      mounted && IdentityRepository.sessionRevision.value == session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  void clear() {
    epoch++;
    tick?.cancel();
    goal.clear();
    setState(() {
      board = null;
      selected = null;
      recipient = null;
      retry = null;
      busy = false;
      message = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      clear();
    } else if (current) {
      load();
    }
  }

  @override
  void dispose() {
    tick?.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    goal.dispose();
    super.dispose();
  }

  Future<void> load([FocusAction? command]) async {
    if (!current || busy) return;
    final ticket = ++epoch;
    tick?.cancel();
    setState(() {
      busy = true;
      message = '';
      selected = null;
      recipient = null;
      retry = null;
      board = null;
    });
    try {
      final result = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, token) => command == null
            ? api.focusBoard(token)
            : api.changeFocus(command, token),
      );
      if (!current || ticket != epoch) return;
      board = result;
      if (command?.action == '开始') goal.clear();
      watch
        ..reset()
        ..start();
      if (result.items.lastOrNull?.state == '计时中') {
        tick = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (timer.tick >= 30) {
            load();
          } else {
            setState(() {});
          }
        });
      }
    } on ApiFailure catch (e) {
      if (!current || ticket != epoch) return;
      message = switch (e.code) {
        'child_required' => '孩子用自己的账号设定目标。家长可在「作品分享」查看孩子选给自己的片段。',
        'trusted_device_required' => '请先在设备管理中确认本机可信。',
        'focus_changed' => '计时或分享权限有变化，请刷新核对。',
        _ => '未能确认结果，请联网刷新或重试。',
      };
      if (e.code == 'network') retry = command;
    } finally {
      if (current && ticket == epoch) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  String duration(int ms) => '${ms ~/ 60000} 分 ${ms ~/ 1000 % 60} 秒';

  Widget preview(FocusBoard b, FocusItem item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('分享预览 · 只发送这一段和你的署名'),
      Text('${item.category} · ${item.goal}'),
      Text('专注 ${item.elapsed ~/ 1000} 秒'),
      if (b.readers.isEmpty) const Text('暂无已核实的同家家长'),
      for (final r in b.readers)
        ListTile(
          title: Text(r.nickname),
          subtitle: Text('${r.home} · ${r.publicId}'),
          selected: recipient == r,
          onTap: () => setState(() => recipient = r),
        ),
      if (recipient case final r?)
        FilledButton(
          onPressed: () => load(
            FocusAction(
              action: '分享',
              revision: b.revision,
              record: item.record,
              reader: [r],
            ),
          ),
          child: Text('仅分享给 ${r.nickname}'),
        ),
      TextButton(
        onPressed: () => setState(() {
          selected = null;
          recipient = null;
        }),
        child: const Text('取消分享'),
      ),
    ],
  );

  List<Widget> history(FocusBoard b) {
    final active = b.items.lastOrNull;
    final running = active?.state == '计时中';
    final ended = b.items
        .where((i) => ['完成', '未完成'].contains(i.state))
        .toList();
    final total = ended.fold<int>(0, (sum, i) => sum + i.elapsed);
    Widget act(String name) => OutlinedButton(
      onPressed: () => load(FocusAction(action: name, revision: b.revision)),
      child: Text(name),
    );
    return [
      if (active != null && (running || active.state == '已暂停')) ...[
        Text(
          '${active.category} · ${active.goal}',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          '${active.state} · ${duration(active.elapsed + (running ? watch.elapsedMilliseconds : 0))}',
        ),
        Wrap(
          spacing: 8,
          children: [act(running ? '暂停' : '继续'), act('完成'), act('未完成')],
        ),
      ] else ...[
        const Text('这次我想做什么？'),
        Wrap(
          spacing: 8,
          children: [
            for (final kind in ['阅读', '作业', '兴趣'])
              ChoiceChip(
                label: Text(kind),
                selected: category == kind,
                onSelected: (_) => setState(() => category = kind),
              ),
          ],
        ),
        TextField(
          controller: goal,
          key: const ValueKey('focusGoal'),
          maxLength: 60,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          decoration: const InputDecoration(labelText: '我的小目标'),
        ),
        FilledButton(
          onPressed: () {
            if (goal.text.trim().isEmpty) {
              setState(() => message = '先写下自己的目标');
              return;
            }
            load(
              FocusAction(
                action: '开始',
                revision: b.revision,
                category: category,
                goal: goal.text.trim(),
              ),
            );
          },
          child: const Text('开始专注'),
        ),
      ],
      const Text('同一账号共用一个计时。离开页面仍会计时，休息时请先暂停。'),
      const Divider(),
      Text(
        '已结束 · 累计 ${duration(total)}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const Text('未完成也记下用过的时间，仅自己可见。'),
      for (final i in ended.reversed)
        Card(
          child: ListTile(
            title: Text('${i.category} · ${i.goal}'),
            subtitle: Text(
              '${minuteLabel(DateTime.fromMillisecondsSinceEpoch(i.started)).replaceFirst("T", " ")}\n${i.state} · ${duration(i.elapsed)}${!i.granted
                  ? ""
                  : i.reader.isEmpty
                  ? "\n原授权已失效，请撤回"
                  : "\n已选 ${i.reader.single.home} · ${i.reader.single.nickname}"}',
            ),
            trailing: i.state != '完成'
                ? null
                : !i.granted
                ? TextButton(
                    onPressed: () => setState(() => selected = i),
                    child: const Text('选这一段'),
                  )
                : TextButton(
                    onPressed: () => load(
                      FocusAction(
                        action: '撤回',
                        revision: b.revision,
                        record: i.record,
                      ),
                    ),
                    child: const Text('撤回'),
                  ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final b = board;
    return Scaffold(
      appBar: AppBar(
        title: const Text('专注与学习回顾'),
        actions: [
          IconButton(
            tooltip: '刷新专注',
            onPressed: busy ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty) Text(message),
          if (retry case final command?)
            TextButton(
              onPressed: () => load(command),
              child: const Text('重试上次操作'),
            ),
          if (b != null)
            if (selected case final item?) preview(b, item) else ...history(b),
        ],
      ),
    );
  }
}
