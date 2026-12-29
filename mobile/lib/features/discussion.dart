part of 'calendar.dart';

class EventDiscussion extends StatefulWidget {
  const EventDiscussion({
    super.key,
    required this.home,
    required this.event,
    required this.repo,
    required this.verify,
  });
  final CalendarHome home;
  final VisibleAppointment event;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  @override
  State<EventDiscussion> createState() => _DiscussionState();
}

class _DiscussionState extends State<EventDiscussion>
    with WidgetsBindingObserver {
  final entry = LockEntry();
  final focus = FocusNode();
  String? photo;
  String shortcutStatus = '';
  bool posting = false;
  final top = ScrollController();

  Future<void> choose(LockChoice mode, [String? attachment]) async {
    if (posting || busy || !active || !sameScope) return;
    setState(() {
      posting = true;
      shortcutStatus = '';
    });
    final success = await entry.enable(mode, () async {
      if (!mounted || !active || !await widget.verify()) return false;
      final view = await send(request('read'));
      return mounted &&
          active &&
          sameScope &&
          (attachment == null ||
              view.lines.any((l) => l.attachment == attachment));
    });
    if (!mounted || !sameScope) return;
    setState(() {
      posting = false;
      photo = success ? attachment : null;
      shortcutStatus = success ? '已请求系统显示，手表需配对并开启通知镜像' : '未开启，请在应用内查看';
    });
  }

  Future<void> openEntry(int ticket) async {
    final attachment = photo;
    VisibleAppointment? latest;
    final mode = await entry.consume(() async {
      if (!mounted ||
          ticket != generation ||
          !active ||
          !await widget.verify()) {
        return false;
      }
      final calendars = await widget.repo.authenticated(
        (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
      );
      latest = calendars.items
          .where((h) => h.selfRef == widget.home.selfRef)
          .expand((h) => h.events)
          .where(
            (e) =>
                e.key == widget.event.key &&
                e.owner == widget.event.owner &&
                e.thread == widget.event.thread,
          )
          .firstOrNull;
      return latest != null &&
          mounted &&
          active &&
          ticket == generation &&
          await widget.verify();
    });
    if (mode == null ||
        !mounted ||
        ticket != generation ||
        !active ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (top.hasClients) top.jumpTo(0);
    if (mode == LockChoice.photo && attachment != null) {
      await refresh(request('photo', attachment: attachment));
    } else if (mode == LockChoice.record) {
      focus.requestFocus();
    } else if (mode == LockChoice.countdown) {
      final today = DateTime.now();
      final start = DateTime.fromMillisecondsSinceEpoch(latest!.start);
      DateTime day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
      final days = day(start).difference(day(today)).inDays;
      setState(
        () => shortcutStatus = days < 0 ? '已过 ${-days} 天' : '还有 $days 天',
      );
    }
  }

  final draft = TextEditingController();
  DiscussionView? data;
  DiscussionRequest? retry;
  ui.Image? preview;
  String image = '', status = '';
  bool busy = false, active = true, picking = false;
  int generation = 0;
  late final Timer poll;
  final session = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get sameScope =>
      session == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  void changedSession() {
    poll.cancel();
    entry.clear();
    setState(clear);
  }

  @override
  void initState() {
    super.initState();
    entry.onClear = () {
      photo = null;
      shortcutStatus = '';
      if (mounted) setState(() {});
    };
    IdentityRepository.receiptScope.addListener(changedSession);
    WidgetsBinding.instance.addObserver(this);
    poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (active && !busy) refresh();
    });
    IdentityRepository.sessionRevision.addListener(changedSession);
    refresh();
  }

  void clear() {
    generation++;
    data = null;
    if (entry.choice == null) shortcutStatus = "";
    draft.clear();
    image = '';
    retry = null;
    preview?.dispose();
    preview = null;
    busy = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (picking) {
      setState(() {});
      return;
    }
    if (!active) {
      setState(clear);
    } else {
      refresh();
    }
  }

  @override
  void dispose() {
    entry.onClear = null;
    entry.clear();
    focus.dispose();
    top.dispose();
    IdentityRepository.receiptScope.removeListener(changedSession);
    poll.cancel();
    IdentityRepository.sessionRevision.removeListener(changedSession);
    WidgetsBinding.instance.removeObserver(this);
    clear();
    draft.dispose();
    super.dispose();
  }

  DiscussionRequest request(
    String action, {
    String? attachment,
    String lead = '',
  }) => DiscussionRequest(
    owner: widget.event.owner,
    key: widget.event.key,
    thread: widget.event.thread,
    action: action,
    operation: attachment ?? const Uuid().v4(),
    assignee: lead,
    message: action == 'comment' ? draft.text.trim() : '',
    image: action == 'comment' ? image : '',
  );

  Future<DiscussionView> send(DiscussionRequest r) =>
      widget.repo.authenticated((api, t) => api.eventDiscussion(r, t));

  Future<void> refresh([DiscussionRequest? write, bool pick = false]) async {
    if (!active || busy || !sameScope) {
      return;
    }
    final ticket = ++generation;
    bool live() => mounted && active && ticket == generation;
    setState(() => busy = true);
    ui.Image? next;
    try {
      if (!await widget.verify() || !live()) throw StateError('session');
      String? selected;
      if (pick) {
        picking = true;
        final bytes = await const MethodChannel('yangyang/reminders')
            .invokeMethod<Uint8List>('journalPhoto')
            .whenComplete(() {
              picking = false;
            });
        if (!live()) return;
        if (bytes != null) selected = base64Encode(bytes);
      }
      if (!await widget.verify() || !live()) throw StateError('session');
      final response = await send(write ?? request('read'));
      if (!live()) return;
      if (response.image.isNotEmpty) {
        final codec = await ui.instantiateImageCodec(
          base64Decode(response.image),
        );
        try {
          next = (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }
      if (!live()) return;
      final view = await send(request('read'));
      if (!live() || !await widget.verify() || !live()) {
        throw StateError('session');
      }
      data = view;
      if (photo != null &&
          !view.lines.any((line) => line.attachment == photo)) {
        entry.clear();
      }
      if (write != null) {
        preview?.dispose();
        preview = next;
        next = null;
        if (write.action != 'photo') {
          retry = null;
          if (write.action == 'comment') {
            draft.clear();
            image = '';
          }
        }
      }
      status = '';
      if (selected != null) {
        if (selected.length > 700000) {
          status = '图片过大，请选择 512 KB 以内的图片';
        } else {
          image = selected;
        }
      }
    } catch (error) {
      if (!live()) return;
      entry.clear();
      final pending = write ?? retry;
      clear();
      if (error is ApiFailure && error.code == 'network') {
        if (pending?.action == 'comment' || pending?.action == 'assign') {
          retry = pending;
        }
        status = '连接中断，正在重新核对权限';
      } else {
        status = '无法打开讨论，请核对权限或图片格式';
      }
    } finally {
      next?.dispose();
      if (mounted && (ticket == generation || !busy)) {
        setState(() => busy = false);
      }
    }
    if (mounted && live() && entry.choice != null) await openEntry(ticket);
  }

  String name(String id) =>
      widget.home.people.where((p) => p.ref == id).firstOrNull?.name ?? '原参与人';

  @override
  Widget build(BuildContext context) {
    final view = active ? data : null;
    final event = widget.event;
    return Scaffold(
      appBar: AppBar(title: const Text('事项讨论')),
      body: SafeArea(
        child: ListView(
          controller: top,
          padding: const EdgeInsets.all(16),
          children: [
            if (status.isNotEmpty) Text(status),
            if (view != null) ...[
              Text(event.title, style: Theme.of(context).textTheme.titleLarge),
              Text('负责人 · ${name(view.lead)}'),
              const Text('仅创建人和参与人可见。参与名单变化后开启新讨论。'),
              if (widget.home.selfRef == event.owner)
                Wrap(
                  children: [
                    for (final id in {
                      event.owner,
                      ...event.guests.map((g) => g.ref),
                    })
                      if (id != view.lead)
                        TextButton(
                          onPressed: busy || retry != null
                              ? null
                              : () => refresh(request('assign', lead: id)),
                          child: Text('交给${name(id)}负责'),
                        ),
                  ],
                ),
              if (retry != null)
                OutlinedButton(
                  onPressed: busy ? null : () => refresh(retry),
                  child: const Text('重试上次操作'),
                )
              else ...[
                TextField(
                  focusNode: focus,
                  controller: draft,
                  maxLength: 500,
                  readOnly: busy,
                  decoration: const InputDecoration(labelText: '写评论'),
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => image.isEmpty
                                ? refresh(null, true)
                                : setState(() => image = ''),
                      child: Text(image.isEmpty ? '附图' : '移除附图'),
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () {
                              if (draft.text.trim().isNotEmpty ||
                                  image.isNotEmpty) {
                                refresh(request('comment'));
                              }
                            },
                      child: const Text('发送评论'),
                    ),
                  ],
                ),
              ],
              if (shortcutStatus.isNotEmpty) Text(shortcutStatus),
              ExpansionTile(
                title: const Text('锁屏与手表快捷入口'),
                children: [
                  const Text('本页单选，最长 15 分钟。系统仅提示解锁查看，退出本页或应用锁生效即关闭。设备支持待验证。'),
                  for (final item in [
                    (LockChoice.countdown, '倒数日'),
                    (LockChoice.record, '快捷记录'),
                  ])
                    ChoiceChip(
                      label: Text(item.$2),
                      selected: entry.choice == item.$1,
                      onSelected: posting || busy
                          ? null
                          : (_) => choose(item.$1),
                    ),
                  for (final line in view.lines.where(
                    (l) => l.attachment.isNotEmpty,
                  ))
                    ChoiceChip(
                      label: Text('照片 · 第 ${view.lines.indexOf(line) + 1} 条'),
                      selected: photo == line.attachment,
                      onSelected: posting || busy
                          ? null
                          : (_) => choose(LockChoice.photo, line.attachment),
                    ),
                  if (!view.lines.any((l) => l.attachment.isNotEmpty))
                    const Text('有附图后可选照片'),
                  TextButton(
                    onPressed: entry.clear,
                    child: const Text('关闭快捷入口'),
                  ),
                ],
              ),
              if (preview != null)
                RawImage(image: preview, height: 180, fit: BoxFit.contain),
              for (final line in view.lines.reversed)
                ListTile(
                  title: Text(name(line.author)),
                  subtitle: Text(line.message),
                  trailing: line.attachment.isEmpty
                      ? null
                      : TextButton(
                          onPressed: busy
                              ? null
                              : () => refresh(
                                  request('photo', attachment: line.attachment),
                                ),
                          child: const Text('查看附图'),
                        ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
