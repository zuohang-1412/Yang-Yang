part of 'calendar.dart';

class ListBoard extends StatefulWidget {
  const ListBoard({
    super.key,
    required this.repo,
    required this.member,
    required this.verify,
  });
  final IdentityRepository repo;
  final String member;
  final Future<bool> Function() verify;
  @override
  State<ListBoard> createState() => _ListBoardState();
}

class _ListBoardState extends State<ListBoard> with WidgetsBindingObserver {
  static const stages = ['待办', '进行中', '已完成'];
  static const priorities = ['普通', '重要', '紧急'];
  final session = IdentityRepository.sessionRevision.value;
  final tag = TextEditingController(), step = TextEditingController();
  CalendarHome? home;
  CalendarEdit? retry;
  late final Timer timer;
  int generation = 0, filter = -1;
  bool active = true, busy = false, dragging = false;
  String error = '', editing = '', search = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!dragging && retry == null && home != null) sync();
    });
    sync();
  }

  void closeEditor() {
    editing = '';
    tag.clear();
    step.clear();
  }

  void reset() {
    generation++;
    setState(() {
      home = null;
      retry = null;
      busy = false;
      dragging = false;
      search = '';
      error = '';
      closeEditor();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) {
      sync();
    } else {
      reset();
    }
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(reset);
    tag.dispose();
    step.dispose();
    super.dispose();
  }

  Future<void> sync([CalendarEdit? edit]) async {
    if (busy ||
        !active ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    final ticket = ++generation;
    bool live() => mounted && ticket == generation && active;
    setState(() => busy = true);
    try {
      if (!await widget.verify() || !live()) throw StateError('session');
      if (edit != null) {
        await widget.repo.authenticated((a, t) => a.saveCalendar(edit, t));
        if (!live()) return;
      }
      final result = await widget.repo.authenticated(
        (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
      );
      if (!live() || !await widget.verify() || !live()) {
        throw StateError('session');
      }
      final next = result.items.singleWhere((h) => h.selfRef == widget.member);
      setState(() {
        if (edit != null || home?.revision != next.revision) closeEditor();
        home = next;
        retry = null;
        error = '';
      });
    } catch (e) {
      if (!live()) return;
      reset();
      setState(() {
        if (e is ApiFailure && e.code == 'network') retry = edit;
        error = e is ApiFailure && e.code == 'refresh'
            ? '日历已更新，请刷新后核对'
            : '暂时无法核对清单，请检查网络和权限';
      });
    } finally {
      if (live()) setState(() => busy = false);
    }
  }

  void update(
    VisibleAppointment e,
    Map<String, dynamic> changes, {
    bool template = false,
  }) {
    final h = home;
    if (h == null || busy || e.owner != h.selfRef || !h.events.contains(e)) {
      return;
    }
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day + 1);
    final card = template
        ? Appointment(
            key: const Uuid().v4(),
            book: e.book,
            title: e.title,
            place: '',
            start: start.millisecondsSinceEpoch,
            end: DateTime(
              now.year,
              now.month,
              now.day + 2,
            ).millisecondsSinceEpoch,
            day: true,
            first: 0,
            second: 0,
            guests: const [],
            steps: [
              for (final s in e.steps) BoardStep(label: s.label, done: false),
            ],
          )
        : Appointment.fromJson({...e.toJson(), ...changes});
    sync(
      CalendarEdit(
        owner: h.selfRef,
        revision: h.revision,
        books: h.books,
        windows: h.windows,
        events: [
          for (final other in h.events)
            if (other.owner == h.selfRef)
              other == e && !template
                  ? card
                  : Appointment.fromJson(other.toJson()),
          if (template) card,
        ],
      ),
    );
  }

  Widget card(VisibleAppointment e) {
    final own = e.owner == widget.member;
    final content = ListTile(
      title: Text(e.title),
      trailing: own
          ? PopupMenuButton<int>(
              tooltip: '移动到',
              onSelected: (i) => update(e, {'stage': i}),
              itemBuilder: (_) => [
                for (var i = 0; i < 3; i++)
                  PopupMenuItem(value: i, child: Text(stages[i])),
              ],
            )
          : null,
      subtitle: Text(
        '${stages[e.stage]} · ${priorities[e.priority]} ${e.tag}\n${stamp(e.start)} · ${e.steps.where((s) => s.done).length}/${e.steps.length}',
      ),
      leading: own
          ? Draggable<VisibleAppointment>(
              data: e,
              onDragStarted: () => dragging = true,
              onDragEnd: (_) => dragging = false,
              feedback: Material(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: const Icon(Icons.drag_indicator),
                ),
              ),
              child: Icon(Icons.drag_indicator, key: ValueKey('drag-${e.key}')),
            )
          : const Icon(Icons.visibility_outlined),
      onTap: own
          ? () => setState(() {
              closeEditor();
              editing = e.key;
              tag.text = e.tag;
            })
          : null,
    );
    return Card(
      key: ValueKey((e.owner, e.key)),
      child: Column(
        children: [
          content,
          for (final s in e.steps)
            CheckboxListTile(
              title: Text(s.label),
              value: s.done,
              onChanged: own
                  ? (done) => update(e, {
                      'steps': [
                        for (final item in e.steps)
                          {...item.toJson(), if (item == s) 'done': done},
                      ],
                    })
                  : null,
              secondary: own && editing == e.key
                  ? IconButton(
                      icon: const Icon(Icons.remove_circle_outline),
                      tooltip: '删除子任务',
                      onPressed: () => update(e, {
                        'steps': [
                          for (final item in e.steps)
                            if (item != s) item.toJson(),
                        ],
                      }),
                    )
                  : null,
            ),
          if (own && editing == e.key)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                children: [
                  TextField(
                    controller: tag,
                    maxLength: 40,
                    decoration: const InputDecoration(labelText: '标签'),
                  ),
                  TextField(
                    controller: step,
                    maxLength: 64,
                    decoration: const InputDecoration(labelText: '新增子任务'),
                  ),
                  FilledButton(
                    onPressed: () => update(e, {
                      'tag': tag.text.trim(),
                      'steps': [
                        for (final s in e.steps) s.toJson(),
                        if (step.text.trim().isNotEmpty)
                          {'label': step.text.trim(), 'done': false},
                      ],
                    }),
                    child: const Text('保存清单'),
                  ),
                ],
              ),
            ),
          if (own)
            Wrap(
              children: [
                TextButton(
                  onPressed: () => update(e, {}, template: true),
                  child: const Text('套用模板'),
                ),
                for (var i = 0; i < 3; i++)
                  ChoiceChip(
                    label: Text(priorities[i]),
                    selected: i == e.priority,
                    onSelected: (_) => update(e, {'priority': i}),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final h = home;
    return Scaffold(
      appBar: AppBar(
        title: const Text('清单与看板'),
        actions: [
          IconButton(
            onPressed: () => sync(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新清单',
          ),
        ],
      ),
      body: h == null
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(error.isEmpty ? (busy ? '正在核对' : '请重新进入清单') : error),
                  if (retry != null)
                    FilledButton(
                      onPressed: () => sync(retry),
                      child: const Text('重试保存'),
                    ),
                ],
              ),
            )
          : SafeArea(
              child: Column(
                children: [
                  const Text('拖动左侧手柄到目标状态，点标题编辑。共享事项仅可查看。'),
                  Row(
                    children: [
                      for (var i = 0; i < 3; i++)
                        Expanded(
                          child: DragTarget<VisibleAppointment>(
                            onAcceptWithDetails: (d) =>
                                update(d.data, {'stage': i}),
                            builder: (_, c, _) => Container(
                              alignment: Alignment.center,
                              height: 50,
                              color: c.isEmpty
                                  ? Theme.of(context)
                                        .colorScheme
                                        .surfaceContainerHigh
                                  : Theme.of(context)
                                        .colorScheme
                                        .primaryContainer,
                              child: Text(stages[i]),
                            ),
                          ),
                        ),
                    ],
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(12),
                      children: [
                        TextField(
                          decoration: const InputDecoration(
                            labelText: '筛选标题或标签',
                          ),
                          onChanged: (v) => setState(() => search = v.trim()),
                        ),
                        Wrap(
                          children: [
                            for (var i = -1; i < 3; i++)
                              ChoiceChip(
                                label: Text(i < 0 ? '全部' : stages[i]),
                                selected: filter == i,
                                onSelected: (_) => setState(() => filter = i),
                              ),
                          ],
                        ),
                        const Text('套用模板会在明天新建私人全天事项，仅复制标题和子任务名称。'),
                        if (busy) const LinearProgressIndicator(),
                        if (h.events.isEmpty) const Text('请先在共享日历添加事项'),
                        for (final e
                            in [...h.events]..sort(
                              (a, b) => a.stage != b.stage
                                  ? a.stage.compareTo(b.stage)
                                  : b.priority.compareTo(a.priority),
                            ))
                          if ((filter < 0 || e.stage == filter) &&
                              (e.title.contains(search) ||
                                  e.tag.contains(search)))
                            card(e),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
