part of 'calendar.dart';

(int, int)? todayOverlap(
  VisibleAppointment a,
  VisibleAppointment b,
  DateTime now,
) {
  final (day, next) = calendarRange(now, '日');
  final start = [
    day.millisecondsSinceEpoch,
    a.start,
    b.start,
  ].reduce((a, b) => a > b ? a : b);
  final end = [
    next.millisecondsSinceEpoch,
    a.end,
    b.end,
  ].reduce((a, b) => a < b ? a : b);
  return start < end ? (start, end) : null;
}

class TodaySources extends StatefulWidget {
  const TodaySources({
    super.key,
    required this.repo,
    required this.verify,
    this.onOpen,
    this.initiallyOpen = false,
  });
  final VoidCallback? onOpen;
  final bool initiallyOpen;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  @override
  State<TodaySources> createState() => _TodaySourcesState();
}

class _TodaySourcesState extends State<TodaySources>
    with WidgetsBindingObserver {
  bool open = false, busy = false;
  int epoch = 0, detail = 0;
  String message = '', preference = '';
  List<CalendarHome> homes = [];
  CalendarHome? home;
  final picks = <(String, String), String>{};
  Timer? timer;

  @override
  void initState() {
    super.initState();
    if (widget.initiallyOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(refresh());
      });
    }
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (open && !busy && home != null) refresh(show: detail);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(close);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && open) close();
  }

  void close() => setState(() {
    epoch++;
    open = busy = false;
    detail = 0;
    homes = [];
    home = null;
    picks.clear();
    message = preference = '';
  });
  Future<void> refresh({String? member, int show = 0, String? save}) async {
    if (!open) widget.onOpen?.call();
    final id = ++epoch;
    final target = member ?? home?.selfRef;
    bool active() => mounted && id == epoch;
    setState(() {
      open = busy = true;
      detail = 0;
      message = '';
      if (member != null || save != null) picks.clear();
      home = null;
      homes = [];
    });
    try {
      if (!await widget.verify() || !active()) return;
      final data = await widget.repo.authenticated(
        (api, t) => api.readCalendar(const CalendarSearch(query: ''), t),
      );
      if (!active()) return;
      final h = target == null
          ? data.items.firstOrNull
          : data.items.where((x) => x.selfRef == target).firstOrNull;
      if (h == null) throw StateError('unavailable');
      if (save != null) {
        await widget.repo.setConflictPreference(h.selfRef, save);
      }
      final pref = await widget.repo.conflictPreference(h.selfRef) ?? '';
      if (!active() || !await widget.verify() || !active()) return;
      setState(() {
        homes = data.items;
        home = h;
        preference = pref;
        if (muted || chosen.length != picks.length) {
          picks.clear();
          if (!muted) message = '来源有变化，请重新选择事项';
        } else if (show > 0) {
          detail = show;
          if (overlap == null) {
            detail = 0;
            message = '今天没有重叠时段';
          }
        }
      });
    } catch (_) {
      if (active()) message = '无法核实来源，请联网重试';
    } finally {
      if (active()) {
        setState(() {
          busy = false;
          if (home == null) {
            picks.clear();
            message = '无法核实来源，请联网重试';
          }
        });
      }
    }
  }

  bool get muted =>
      preference == 'off' ||
      (int.tryParse(preference) ?? 0) > DateTime.now().millisecondsSinceEpoch;
  List<VisibleAppointment> get events => [
    for (final e in home!.events)
      if (todayOverlap(e, e, DateTime.now()) != null) e,
  ];
  List<VisibleAppointment> get chosen => [
    for (final key in picks.keys)
      for (final e in events)
        if ((e.owner, e.key) == key && picks[key] == jsonEncode(e.toJson())) e,
  ];
  (int, int)? get overlap {
    final pair = chosen;
    return pair.length == 2
        ? todayOverlap(pair.first, pair.last, DateTime.now())
        : null;
  }

  String owner(VisibleAppointment e) => e.owner == home!.selfRef
      ? '我'
      : '${home!.people.where((p) => p.ref == e.owner).firstOrNull?.name ?? "家人"} · ${e.owner.substring(0, 5)}';
  Widget action(String label, VoidCallback tap) =>
      TextButton(onPressed: tap, child: Text(label));
  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (!open || !widget.initiallyOpen)
        action(open ? '收起今天' : '今天', open ? close : () => refresh()),
      if (open && busy) const Text('正在核对来源…'),
      if (open && !busy) ...[
        if (message.isNotEmpty) Text(message),
        action('重新核对来源', () => refresh(show: detail)),
        if (home case final h?) ...[
          Wrap(
            children: [
              for (final x in homes)
                ChoiceChip(
                  label: Text('${x.name} · ${x.selfRef.substring(0, 5)}'),
                  selected: x == h,
                  onSelected: (_) => refresh(member: x.selfRef),
                ),
            ],
          ),
          if (muted) ...[
            Text(
              preference == 'off'
                  ? '本家冲突提示已关闭'
                  : '本家冲突提示暂缓至 ${stamp(int.parse(preference))}',
            ),
            action('恢复冲突提示', () => refresh(save: '')),
          ] else ...[
            if (detail == 0) ...[
              const Text('选两项查看时间冲突。只核对所选日程，不修改或发送。'),
              if (events.isEmpty) const Text('今天没有可选日程'),
              for (final e in events)
                CheckboxListTile(
                  title: Text(e.title),
                  subtitle: Text(
                    '${owner(e)} · ${stamp(e.start)} 至 ${stamp(e.end)}',
                  ),
                  value: picks.containsKey((e.owner, e.key)),
                  onChanged: (v) => setState(() {
                    message = '';
                    if (v == true && picks.length < 2) {
                      picks[(e.owner, e.key)] = jsonEncode(e.toJson());
                    } else if (v != true) {
                      picks.remove((e.owner, e.key));
                    }
                  }),
                ),
              if (picks.length == 2) action('查看冲突建议', () => refresh(show: 1)),
            ] else if (overlap case final span?) ...[
              Text('两项安排时间重叠，建议另选时段\n${stamp(span.$1)} 至 ${stamp(span.$2)}'),
              for (final (i, e) in chosen.indexed) ...[
                Text('${owner(e)} · ${e.title}'),
                action('回查来源 ${i + 1}', () => refresh(show: i + 2)),
                if (detail == i + 2)
                  Text(
                    '原日程 · ${owner(e)} · ${e.title}\n${stamp(e.start)} 至 ${stamp(e.end)}\n${e.place} ${e.book}',
                  ),
              ],
              action('重新选择', () => refresh(member: h.selfRef)),
            ],
            Wrap(
              children: [
                action(
                  '暂缓一小时',
                  () => refresh(
                    save: DateTime.now()
                        .add(const Duration(hours: 1))
                        .millisecondsSinceEpoch
                        .toString(),
                  ),
                ),
                action('关闭此类提示', () => refresh(save: 'off')),
              ],
            ),
          ],
        ],
      ],
    ],
  );
}
