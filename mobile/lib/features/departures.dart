part of 'calendar.dart';

class _Departures extends StatefulWidget {
  const _Departures({
    super.key,
    required this.home,
    required this.repo,
    required this.verify,
  });
  final CalendarHome home;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  @override
  State<_Departures> createState() => _DeparturesState();
}

class _DeparturesState extends State<_Departures> {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get current =>
      mounted &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  CheckCalendar? choices;
  String? selected, owner;
  bool picking = false;
  Future<void> pick() async {
    clear();
    setState(() {
      busy = true;
      editing = false;
      note = '';
    });
    try {
      if (!await widget.verify() || !current) throw StateError('session');
      owner = await widget.repo.diaryOwner();
      if (!current || owner == null) throw StateError('owner');
      choices = await widget.repo.checks(
        owner!,
        revision,
        active: () => current,
      );
      if (!current) return;
      picking = true;
    } catch (_) {
      note = '没有可用的个人时间，请手填';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void invalidate() {
    if (mounted) {
      setState(() {
        open = false;
        cards = [];
        clear();
        timer?.cancel();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(invalidate);
  }

  bool editing = true;
  bool open = false, busy = false;
  String? recipient;
  String note = '';
  String nonce = const Uuid().v4();
  final when = TextEditingController(), where = TextEditingController();
  DepartureCard? preview;
  List<DepartureCard> cards = [];
  Timer? timer;
  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(invalidate);
    timer?.cancel();
    when.dispose();
    where.dispose();
    super.dispose();
  }

  void clear() {
    picking = false;
    selected = owner = null;
    choices = null;
    preview = null;
    nonce = const Uuid().v4();
    recipient = null;
    when.clear();
    where.clear();
  }

  Future<void> run([String action = 'read', String token = '']) async {
    if (busy || !current) return;
    final h = widget.home;
    final draft = action == 'preview' || action == 'send';
    final date = DateTime.tryParse(when.text.trim());
    final place = where.text.trim();
    if (draft &&
        (recipient == null ||
            date == null ||
            !date.isAfter(DateTime.now()) ||
            date.toString().substring(0, 16) != when.text.trim() ||
            place.isEmpty ||
            place.length > 100)) {
      setState(() => note = '请选择陪同人，填写未来的出发时间和地点（最多 100 字）');
      return;
    }
    if (draft && selected != null && checkMinute(selected!) == null) {
      clear();
      setState(() => note = '本地时间已变化，请重新选择');
      return;
    }
    if (draft && selected != null && date!.isAfter(checkMinute(selected!)!)) {
      setState(() => note = '出发时间不能晚于检查时间');
      return;
    }
    setState(() {
      editing = action == 'read';
      busy = true;
      note = '';
    });
    try {
      if (!await widget.verify() || !mounted) throw StateError('session');
      if (!current) throw StateError('session');
      if (draft) {
        final body = DepartureDraft(
          owner: h.selfRef,
          recipient: recipient!,
          nonce: nonce,
          start: date!.millisecondsSinceEpoch,
          place: place,
          token: token,
        );
        final result = await widget.repo.authenticated((a, t) async {
          if (!current) throw StateError('session');
          if (selected case final time?) {
            final latest = await widget.repo.checks(
              owner!,
              revision,
              active: () => current,
              expected: choices!.version,
            );
            final check = checkMinute(time)!;
            if (!current ||
                !latest.times.contains(time) ||
                !check.isAfter(DateTime.now()) ||
                !date.isAfter(DateTime.now()) ||
                date.isAfter(check)) {
              throw StateError('changed');
            }
          }
          return a.departurePreview(body, t);
        });
        if (!current || !await widget.verify() || !current) {
          throw StateError("session");
        }
        if (action == 'preview') {
          preview = result;
          return;
        }
        clear();
      }
      final request = ScheduleRequest(
        owner: h.selfRef,
        action: draft ? 'read' : action,
        token: draft ? '' : token,
      );
      final result = await widget.repo.authenticated(
        (a, t) => a.departureTasks(request, t),
      );
      if (!current || !await widget.verify() || !current) {
        throw StateError('session');
      }
      cards = result.cards.reversed.toList();
    } catch (_) {
      if (!mounted) return;
      cards = [];
      clear();
      note = '请联网刷新，核对权限、时间和已有任务后再操作';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(String label, VoidCallback tap) =>
      TextButton(onPressed: busy ? null : tap, child: Text(label));
  String offset(int start) {
    final minutes = DateTime.fromMillisecondsSinceEpoch(start)
        .timeZoneOffset
        .inMinutes;
    return '${minutes < 0 ? "-" : "+"}${(minutes.abs() ~/ 60).toString().padLeft(2, "0")}:${(minutes.abs() % 60).toString().padLeft(2, "0")}';
  }

  String details(DepartureCard c) =>
      '${c.peer}\n出发 ${DateTime.fromMillisecondsSinceEpoch(c.start).toString().substring(0, 16)} 本地时间（UTC${offset(c.start)}） · ${c.place}';
  @override
  Widget build(BuildContext context) {
    final h = widget.home;
    return Column(
      children: [
        button(open ? '收起陪同任务' : '陪同任务', () {
          setState(() {
            open = !open;
            clear();
            cards = [];
            note = '';
          });
          timer?.cancel();
          if (open) {
            run();
            timer = Timer.periodic(const Duration(seconds: 15), (_) => run());
          }
        }),
        if (open) ...[
          button('刷新陪同任务', () => run()),
          if (note.isNotEmpty) Text(note),
          for (final c in cards) ...[
            Text(
              '${c.incoming ? "收到" : "发出"} · ${const {"pending": "等待接受", "accepted": "已约好", "declined": "已拒绝", "withdrawn": "已撤回", "cancelled": "已取消", "expired": "已过期"}[c.state]}',
            ),
            if (c.incoming &&
                (c.state == 'cancelled' || c.state == 'withdrawn'))
              Text('安排变更 · ${c.token.substring(0, c.token.length.clamp(0, 8))}')
            else if (c.start != 0)
              Text(
                '安排编号 · ${c.token.substring(0, c.token.length.clamp(0, 8))}',
              ),
            Text(c.start == 0 ? c.peer : details(c)),
            if (c.state == 'pending' && c.incoming)
              Wrap(
                children: [
                  button('接受陪同', () => run('accept', c.token)),
                  button('拒绝陪同', () => run('decline', c.token)),
                ],
              ),
            if (c.state == 'pending' && !c.incoming)
              button('撤回陪同', () => run('withdraw', c.token)),
            if (c.state == 'accepted')
              button('取消本次陪同', () => run('cancel', c.token)),
          ],
          const Text('新建陪同 · 只分享出发时间和地点，请勿填写病历或备注。暂停个人提醒不会取消约定。'),
          if (preview case final p?) ...[
            Text('仅发给 ${details(p)}'),
            button(
              '修改安排',
              () => setState(() {
                preview = null;
                nonce = const Uuid().v4();
              }),
            ),
            button('确认发送陪同邀请', () => run('send', p.token)),
          ] else ...[
            if (!picking && selected == null) button('从个人日历选择时间', pick),
            if (picking) ...[
              const Text('本人点选一项，仅取时间。没有未来的检查日可改用手填。'),
              for (final time in choices!.times)
                if (checkMinute(time)?.isAfter(DateTime.now()) ?? false)
                  button(
                    '检查 · $time',
                    () => setState(() {
                      selected = time;
                      picking = false;
                      when.text = time;
                    }),
                  ),
            ],
            if (selected != null)
              Text('检查时间 $selected（仅本人可见）\n请核对下方出发时间，可提前，不能晚于检查。'),
            if (picking || selected != null)
              button('清空并手填', () => setState(clear)),
            for (final person in h.people)
              if (person.ref != h.selfRef)
                ChoiceChip(
                  label: Text(
                    '陪同人 · ${person.name} · ${person.ref.substring(0, 8)}',
                  ),
                  selected: recipient == person.ref,
                  onSelected: busy
                      ? null
                      : (_) => setState(() => recipient = person.ref),
                ),
            TextField(
              key: const ValueKey('departureTime'),
              controller: when,
              enabled: !busy || editing,
              decoration: const InputDecoration(
                labelText: '本地出发时间 YYYY-MM-DD HH:mm',
              ),
            ),
            TextField(
              key: const ValueKey('departurePlace'),
              controller: where,
              enabled: !busy || editing,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '出发地点'),
            ),
            if (!picking) button('预览陪同邀请', () => run('preview')),
          ],
        ],
      ],
    );
  }
}
