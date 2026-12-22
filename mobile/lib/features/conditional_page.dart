part of 'reminders.dart';

@visibleForTesting
DateTime Function() draftClock = DateTime.now;

class _Drafts extends StatefulWidget {
  const _Drafts(this.b);
  final _BellState b;
  @override
  State<_Drafts> createState() => _DraftState();
}

class _DraftState extends State<_Drafts> with WidgetsBindingObserver {
  int epoch = 0;
  String message = '';
  bool busy = false;
  int? selected;
  Map<String, String> homes = {};
  _BellState get b => widget.b;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    b.signals.addListener(redraw);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(reset);
    expiry?.cancel();
    b.signals.removeListener(redraw);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) reset();
  }

  Timer? expiry;
  void redraw() => setState(() {});
  Future<void> toggle(int i, bool on) async {
    reset();
    b.generation++;
    b.ends.putIfAbsent('$i', () => '99991231');
    b.logRule(i, on ? '已开启' : '已暂停 · 跳过排队任务');
    b.setState(() {
      if (on) {
        b.enabledDrafts.add(i);
      } else {
        b.enabledDrafts.remove(i);
        b.cancelWindow(i);
      }
    });
    if (!await b.save() && mounted) {
      b.enabledDrafts.remove(i);
      setState(() => message = '设置保存失败');
    }
    if (mounted && b.active) await b.pollDrafts();
  }

  void reset() => setState(() {
    expiry?.cancel();
    epoch++;
    homes = {};
    busy = false;
    selected = null;
    message = '';
  });
  Future<void> run(int rule, {String? scope}) async {
    expiry?.cancel();
    if (busy) return;
    final ticket = ++epoch;
    final now = draftClock();
    final owner = b.widget.owner;
    final repo = b.widget.repo;
    bool live() =>
        mounted && ticket == epoch && b.active && b.widget.owner == owner;
    setState(() {
      busy = true;
      homes = {};
      selected = null;
      message = '';
    });
    try {
      final warning = windowWarning(rule, now);
      if (warning != null) {
        message = warning;
        return;
      }
      Map<String, String> options = {};
      String? capacityToken;
      Future<String> read() async {
        if (!live() || await repo.diaryOwner() != owner || !live()) {
          throw StateError('session');
        }
        if (rule == 2) {
          final q = await repo.authenticated((a, t) => a.quotaUsage(t));
          if (q.owner != owner) throw StateError('owner');
          capacityToken = conditionKey(
            2,
            now,
            used: q.usedBytes,
            limit: q.limitBytes,
          );
          return spaceNotice(q.usedBytes, q.limitBytes);
        }
        if (scope == null) {
          final rows = await diaryRows(owner);
          if (!live()) throw StateError('session');
          return personalDraft(rule, now, owner, rows);
        }
        final profile = await repo.authenticated((a, t) => a.myProfile(t));
        if (!live() || profile.yangyangId != owner) throw StateError('owner');
        final data = await repo.authenticated(
          (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
        );
        if (!live()) throw StateError('session');
        if (scope.isNotEmpty &&
            data.items.where((h) => roster(h) == scope).length != 1) {
          throw StateError('scope');
        }
        if (scope.isEmpty) {
          options = {
            for (final (index, h) in data.items.indexed)
              roster(h):
                  '${index + 1}. ${h.name} · ${h.selfRef.characters.take(5)}',
          };
          return options.isEmpty ? "暂无获准家庭" : "请选择一个家庭";
        }
        final start = DateTime(now.year, now.month, now.day);
        final end = DateTime(now.year, now.month, now.day + 1);
        return [
          for (final h in data.items)
            if (roster(h) == scope) ...[
              '${h.name} · 可见安排',
              for (final e in h.events)
                if (e.start < end.millisecondsSinceEpoch &&
                    e.end > start.millisecondsSinceEpoch)
                  '${stamp(e.start)} ${e.title}',
            ],
        ].join('\n');
      }

      final first = await read();
      final keys = jsonEncode(options);
      if (!live()) return;
      final latest = await read();
      if (!live() || await repo.diaryOwner() != owner || !live()) return;
      final finish = draftClock();
      message =
          first == latest &&
              keys == jsonEncode(options) &&
              dayCode(now) == dayCode(finish) &&
              windowWarning(rule, finish) == null
          ? latest
          : '授权、数据或时间已变化，请重新核对';
      if (message == latest) {
        homes = options;
        final token = scope == null && b.enabledDrafts.contains(rule)
            ? (rule == 2 ? capacityToken : conditionKey(rule, finish))
            : null;
        if (token != null && !b.expired(rule)) {
          b.logRule(rule, '已核对');
          b.pendingDrafts.remove(rule);
          b.acknowledged['$rule'] = token;
          b.setState(() {});
          b.changed?.call();
          unawaited(b.save());
        }
        bool checking = false;
        expiry = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (!live() ||
              timer.tick >= 15 ||
              windowWarning(rule, draftClock()) != null ||
              dayCode(now) != dayCode(draftClock())) {
            reset();
          } else if (!checking &&
              (scope != null || rule == 2) &&
              timer.tick % 3 == 0) {
            checking = true;
            unawaited(
              read()
                  .then((value) {
                    if (live() &&
                        (value != latest || jsonEncode(options) != keys)) {
                      reset();
                    }
                  })
                  .catchError((Object _) {
                    if (live()) reset();
                  })
                  .whenComplete(() => checking = false),
            );
          }
        });
      }
    } catch (_) {
      if (live()) message = '无法核实权限或数据，请联网重试';
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('条件草稿')),
    body: !b.valid
        ? const SizedBox()
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextButton(
                onPressed: !b.active
                    ? null
                    : () async {
                        reset();
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => _Controls(b)),
                        );
                        if (mounted) redraw();
                      },
                child: const Text('管理自动化'),
              ),
              const Text(
                '开启开关允许前台按分钟核验身份和对应条件（空间检查需读取用量），铃铛显示待确认。点标题单次检查，结果 15 秒后清除。不会改账、发送或购买。',
              ),
              for (final (i, title) in [
                '早晨 · 本机本人日程',
                '月底 · 本机个人账目',
                '空间 · 本人剩余不足 10%',
              ].indexed)
                ListTile(
                  title: Text(title),
                  subtitle: b.pendingDrafts.containsKey(i)
                      ? const Text('待确认')
                      : null,
                  trailing: Switch(
                    value: b.enabledDrafts.contains(i),
                    onChanged: busy || !b.active ? null : (v) => toggle(i, v),
                  ),
                  selected: selected == i,
                  onTap: busy || !b.active
                      ? null
                      : () {
                          reset();
                          setState(() => selected = i);
                        },
                ),
              if (selected != null)
                FilledButton(
                  onPressed: () => run(selected!),
                  child: const Text('仅本次允许读取并检查'),
                ),
              if (busy) const LinearProgressIndicator(),
              if (!busy && selected == null)
                TextButton(
                  onPressed: () => run(0, scope: ''),
                  child: const Text('早晨仅本次核对可见家庭'),
                ),
              if (message.isNotEmpty) Text(message),
              for (final h in homes.entries)
                TextButton(
                  onPressed: () => run(0, scope: h.key),
                  child: Text('仅本次查看 ${h.value} 的获准安排'),
                ),
            ],
          ),
  );
}

class _Controls extends StatefulWidget {
  const _Controls(this.b);
  final _BellState b;
  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  _BellState get b => widget.b;
  String? info;
  bool paused = false, busy = true;
  List<String> history = [];
  String error = '';
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(redraw);
    load();
  }

  void redraw() => setState(() {});
  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(redraw);
    super.dispose();
  }

  Future<void> load([String? action]) async {
    try {
      final data = await automationStatus(
        b.widget.owner,
        b.verifyOwner,
        action: action,
      );
      info = data.info;
      paused = data.paused;
      history = data.history;
    } catch (_) {
      error = '无法核实，请重新打开';
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> change(int i, String action) async {
    setState(() => busy = true);
    if (action == '删除' &&
        await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('删除此规则？'),
                content: const Text('停止排队任务，保留待办、账目和历史。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('取消'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('确认删除'),
                  ),
                ],
              ),
            ) !=
            true) {
      if (mounted) setState(() => busy = false);
      return;
    }
    if (!mounted) return;
    if (!b.active) {
      setState(() => busy = false);
      return;
    }
    b.controls++;
    b.generation++;
    if (i < 0) {
      if (action == '修改') {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => _BirthdayPage(b)),
        );
        await load();
      } else {
        await load(action);
      }
      return;
    }
    final key = '$i';
    if (action == '修改') {
      final now = draftClock();
      final date = await showDatePicker(
        context: context,
        firstDate: DateTime(now.year, now.month, now.day),
        lastDate: DateTime(now.year + 10),
        initialDate: now,
      );
      if (!mounted) return;
      if (!b.active) {
        setState(() => busy = false);
        return;
      }
      if (date == null) {
        setState(() => busy = false);
        return;
      }
      b.ends[key] = dayCode(date);
    } else if (action == '恢复') {
      b.enabledDrafts.add(i);
    } else {
      b.enabledDrafts.remove(i);
      b.cancelWindow(i);
      if (action == '删除') b.ends.remove(key);
    }
    b.generation++;
    b.logRule(
      i,
      action == '恢复' || action == '修改' ? '已$action' : '已$action · 跳过排队任务',
    );
    b.changed?.call();
    if (!await b.save()) {
      error = '保存失败，请重试';
    }
    if (mounted) setState(() => busy = false);
  }

  Widget card(int i, String title, bool stopped) => Column(
    children: [
      Text('$title · ${stopped ? "已暂停" : "已开启"}'),
      Wrap(
        children: [
          for (final action in ['修改', stopped ? '恢复' : '暂停', '删除'])
            TextButton(
              onPressed: busy ? null : () => change(i, action),
              child: Text(action),
            ),
        ],
      ),
    ],
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('自动化与历史')),
    body: !b.valid
        ? const SizedBox()
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (error.isNotEmpty) Text(error),
              if (info != null) card(-1, info!, paused),
              const Text('生日修改需重新填写并确认持续授权。恢复从下次触发开始。条件规则可修改截止日（含当天）。'),
              for (final i in [0, 1, 2])
                if (b.ends.containsKey('$i') || b.enabledDrafts.contains(i))
                  card(
                    i,
                    "${['早晨', '月底', '空间'][i]} · ${b.expired(i)
                        ? '已到期'
                        : (b.ends['$i'] ?? '99991231') == '99991231'
                        ? '长期'
                        : '至 ${b.ends["$i"]}'}",
                    !b.enabledDrafts.contains(i),
                  ),
              const Divider(),
              const Text('执行历史 · 本机'),
              for (final line in ([
                ...history,
                ...b.history,
              ]..sort((a, b) => b.compareTo(a))))
                Text(line),
            ],
          ),
  );
}
