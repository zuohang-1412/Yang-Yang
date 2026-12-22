import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
part "text_todo.dart";
part 'today_sources.dart';
part 'common_week.dart';

(DateTime, DateTime) calendarRange(DateTime d, String mode) {
  final start = DateTime(d.year, d.month, switch (mode) {
    '月' => 1,
    '周' => d.day - d.weekday + 1,
    _ => d.day,
  });
  return (
    start,
    mode == '月'
        ? DateTime(d.year, d.month + 1)
        : DateTime(start.year, start.month, start.day + (mode == '周' ? 7 : 1)),
  );
}

List<String> calendarSignals(Calendars data, int now, int category) => [
  for (final h in data.items)
    for (final e in h.events)
      if (category == 0 && e.changed > 0 && e.owner != h.selfRef)
        'change:${h.selfRef}:${e.owner}:${e.key}:${e.changed}'
      else if (category == 1 && now < e.start)
        for (final m in [e.first, e.second])
          if (m > 0 && now >= e.start - m * 60000)
            'due:${h.selfRef}:${e.owner}:${e.key}:${e.start}:$m',
];

String stamp(int ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms).toString().substring(0, 16);

String roster(CalendarHome h) => jsonEncode([
  h.selfRef,
  h.name,
  h.revision,
  for (final p in h.people) [p.ref, p.name],
]);

class SharedCalendar extends StatefulWidget {
  const SharedCalendar({super.key, required this.repo, required this.verify});
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  @override
  State<SharedCalendar> createState() => _CalendarState();
}

class _CalendarState extends State<SharedCalendar>
    with WidgetsBindingObserver, _Common {
  Calendars? data;
  String? ref;
  (String, int)? snapshot;
  bool open = false, busy = false, day = false;
  String mode = '日', error = '', book = '', key = '', query = '';
  DateTime date = DateTime.now();
  final selected = <String>{}, guests = <String>{};
  final name = TextEditingController(),
      title = TextEditingController(),
      place = TextEditingController(),
      start = TextEditingController(),
      end = TextEditingController(),
      search = TextEditingController();
  int first = 0, second = 0;
  Timer? timer;
  int generation = 0;
  CalendarHome? get home =>
      data?.items.where((h) => h.selfRef == ref).firstOrNull;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    timer = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (!open || busy || data == null || writing || checking != null) {
        return;
      }
      if (candidate != null && home != null) {
        await validatePreview(home!);
        return;
      }
      final recheck = result != null;
      final before = (ref, partner, monday);
      final expected = sequence + 1;
      await load();
      if (!mounted ||
          !recheck ||
          sequence != expected ||
          before != (ref, partner, monday)) {
        return;
      }
      final live = home;
      if (live != null &&
          live.people.any((p) => p.ref == partner) &&
          monday! >= commonMonday()) {
        await requestWeek(live, 'check', () => load());
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    for (final c in [name, title, place, start, end, search]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!open) return;
    if (state == AppLifecycleState.resumed) {
      load();
    } else {
      generation++;
      forgetWeek();
      setState(() {
        data = null;
        busy = false;
      });
    }
  }

  void reset() {
    key = '';
    book = '';
    guests.clear();
    day = false;
    first = second = 0;
    for (final c in [name, title, place, start, end]) {
      c.clear();
    }
  }

  void choose(CalendarHome? h) {
    forgetWeek();
    reset();
    ref = h?.selfRef;
    snapshot = h == null ? null : (h.selfRef, h.revision);
    selected.clear();
    if (h != null) selected.addAll(h.people.map((p) => p.ref));
  }

  Future<void> load([CalendarEdit? edit, CalendarHome? expected]) async {
    invalidateWeek();
    final id = ++generation;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (!await widget.verify() || !mounted || id != generation) return;
      if (expected != null) {
        final latest = await widget.repo.authenticated(
          (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
        );
        if (!mounted ||
            id != generation ||
            !await widget.verify() ||
            !mounted ||
            id != generation) {
          return;
        }
        if (!latest.items.any((x) => roster(x) == roster(expected))) {
          setState(() {
            data = null;
            reset();
            error = '成员或日历已变化，请刷新后重新核对';
          });
          return;
        }
      }
      if (edit != null) {
        await widget.repo.authenticated((a, t) => a.saveCalendar(edit, t));
      }
      if (!mounted || id != generation) return;
      final result = await widget.repo.authenticated(
        (a, t) => a.readCalendar(CalendarSearch(query: query), t),
      );
      if (!mounted ||
          id != generation ||
          !await widget.verify() ||
          !mounted ||
          id != generation) {
        return;
      }
      final markers = {
        for (final item in result.items)
          item.selfRef: await widget.repo.pendingOperation(item.selfRef),
      };
      if (!mounted || id != generation) return;
      setState(() {
        data = result;
        final live = home;
        if (live != null && snapshot != (live.selfRef, live.revision)) {
          reset();
          snapshot = (live.selfRef, live.revision);
          if (edit == null) error = "日历已更新，已清空旧表单，请重新核对";
        }
        if (home == null) choose(result.items.firstOrNull);
        pendingPlan = markers[ref];
        if (edit != null) reset();
      });
    } catch (_) {
      if (mounted && id == generation) {
        setState(() {
          data = null;
          error = '未能确认最新权限或保存结果，请联网重试并核对日历';
        });
      }
    } finally {
      if (mounted && id == generation) setState(() => busy = false);
    }
  }

  void save(
    CalendarHome h, {
    String? books,
    List<Slot>? windows,
    Appointment? event,
    String? remove,
    bool checkRoster = false,
  }) {
    if (busy ||
        query.isNotEmpty ||
        h != home ||
        snapshot != (h.selfRef, h.revision)) {
      return;
    }
    load(
      CalendarEdit(
        owner: h.selfRef,
        revision: h.revision,
        books: books ?? h.books,
        windows: windows ?? h.windows,
        events: [
          for (final e in h.events)
            if (e.owner == h.selfRef && e.key != event?.key && e.key != remove)
              Appointment.fromJson(e.toJson()),
          ?event,
        ],
      ),
      checkRoster ? h : null,
    );
  }

  void submit(CalendarHome h, [String? target]) {
    final a = DateTime.tryParse(start.text.trim()),
        b = DateTime.tryParse(end.text.trim());
    if (a == null || (!day || target != null) && b == null) {
      setState(() => error = '请填写起止时间');
      return;
    }
    final s = day && target == null ? DateTime(a.year, a.month, a.day) : a;
    final finish = day && target == null
        ? DateTime(a.year, a.month, a.day + 1)
        : b!;
    if (!finish.isAfter(s) || s.year < 1971 || finish.year > 2100) {
      setState(() => error = '请核对日期和起止顺序');
      return;
    }
    final l = s.millisecondsSinceEpoch, r = finish.millisecondsSinceEpoch;
    if (target != null) {
      save(
        h,
        windows: [
          ...h.windows,
          Slot(ref: target, start: l, end: r),
        ],
      );
      return;
    }
    if (title.text.trim().isEmpty ||
        book.isEmpty ||
        first > 0 && first == second) {
      setState(() => error = '请选择日历、填写标题并使用不同提醒时间');
      return;
    }
    if (key.isEmpty) key = const Uuid().v4();
    save(
      h,
      event: Appointment(
        key: key,
        book: book,
        title: title.text.trim(),
        place: place.text.trim(),
        start: l,
        end: r,
        day: day,
        first: first,
        second: second,
        guests: [for (final g in guests) CalendarRef(ref: g)],
      ),
    );
  }

  Widget field(TextEditingController c, String label) => TextField(
    controller: c,
    decoration: InputDecoration(labelText: label),
  );
  Widget button(String label, VoidCallback f) =>
      TextButton(onPressed: busy ? null : f, child: Text(label));
  String who(CalendarHome h, String id) =>
      '${h.people.firstWhere((p) => p.ref == id).name} · ${id.substring(0, 5)}';
  Widget reminder(int n, int value, ValueChanged<int> update) => Wrap(
    children: [
      Text('提醒$n'),
      for (final m in [0, 10, 30, 60, 1440])
        ChoiceChip(
          label: Text(m == 0 ? '关闭' : '提前$m分'),
          selected: value == m,
          onSelected: (_) => setState(() => update(m)),
        ),
    ],
  );
  List<Widget> editor(CalendarHome h) => [
    field(name, '新日历名称'),
    button('建立日历', () {
      final b = name.text.trim();
      if (b.isEmpty || h.books.split('\n').contains(b)) {
        setState(() => error = '请填写不同的名称');
        return;
      }
      save(h, books: [if (h.books.isNotEmpty) h.books, b].join('\n'));
    }),
    Wrap(
      children: [
        for (final b in h.books.split('\n'))
          if (b.isNotEmpty)
            ChoiceChip(
              label: Text(b),
              selected: book == b,
              onSelected: (_) => setState(() => book = b),
            ),
      ],
    ),
    field(title, '事项标题'),
    field(place, '地点（选填）'),
    CheckboxListTile(
      title: const Text('全天（按创建地当天）'),
      value: day,
      onChanged: (v) => setState(() => day = v!),
    ),
    field(start, '开始 YYYY-MM-DD HH:mm 或含时区的时间'),
    if (!day) field(end, '结束 YYYY-MM-DD HH:mm'),
    reminder(1, first, (v) => first = v),
    reminder(2, second, (v) => second = v),
    const Text('参与人可看标题、时间与地点。改期后按新时间提醒。'),
    for (final p in h.people)
      if (p.ref != ref)
        FilterChip(
          label: Text(who(h, p.ref)),
          selected: guests.contains(p.ref),
          onSelected: (v) =>
              setState(() => v ? guests.add(p.ref) : guests.remove(p.ref)),
        ),
    button(key.isEmpty ? '保存事项' : '更新事项与授权', () => submit(h)),
    button('清空表单', () => setState(reset)),
    if (!day) ...[
      const Text('仅分享上方起止范围内的空闲时段。已有参与人权限另行管理。'),
      for (final p in h.people)
        if (p.ref != ref)
          button('分享空闲给 ${who(h, p.ref)}', () => submit(h, p.ref)),
    ],
    for (final w in h.windows)
      button(
        '撤回 ${who(h, w.ref)} ${stamp(w.start)} 至 ${stamp(w.end)}',
        () => save(h, windows: [...h.windows]..remove(w)),
      ),
  ];
  List<Widget> view(CalendarHome h) {
    final (a, b) = calendarRange(date, mode);
    bool visible(String id, int l, int r) =>
        selected.contains(id) &&
        l < b.millisecondsSinceEpoch &&
        r > a.millisecondsSinceEpoch;
    Color color(String id) =>
        Colors.primaries[h.people.indexWhere((p) => p.ref == id) %
            Colors.primaries.length];
    return [
      Wrap(
        children: [
          for (final x in data!.items)
            ChoiceChip(
              label: Text('${x.name} · ${x.selfRef.substring(0, 5)}'),
              selected: ref == x.selfRef,
              onSelected: busy
                  ? null
                  : (_) {
                      setState(() {
                        choose(x);
                        search.clear();
                        query = '';
                        data = null;
                      });
                      load();
                    },
            ),
        ],
      ),
      Wrap(
        children: [
          for (final p in h.people)
            FilterChip(
              avatar: Icon(Icons.circle, color: color(p.ref)),
              label: Text('${who(h, p.ref)}${p.ref == ref ? "（我）" : ""}'),
              selected: selected.contains(p.ref),
              onSelected: (v) => setState(
                () => v ? selected.add(p.ref) : selected.remove(p.ref),
              ),
            ),
        ],
      ),
      Wrap(
        children: [
          for (final m in ['日', '周', '月'])
            ChoiceChip(
              label: Text(m),
              selected: m == mode,
              onSelected: (_) => setState(() => mode = m),
            ),
          button('${a.toString().substring(0, 10)} 选日期', () async {
            final d = await showDatePicker(
              context: context,
              initialDate: date,
              firstDate: DateTime(1971),
              lastDate: DateTime(2101),
            );
            if (mounted && d != null) setState(() => date = d);
          }),
        ],
      ),
      field(search, '在当前范围查标题'),
      Wrap(
        children: [
          button('搜索', () {
            query = search.text.trim();
            load();
          }),
          button('清除搜索', () {
            search.clear();
            query = '';
            load();
          }),
        ],
      ),
      const Text('本地时间 · 未授权时段未知，不能视为空闲'),
      for (final w in h.slots)
        if (visible(w.ref, w.start, w.end))
          Text('${who(h, w.ref)} 空闲 ${stamp(w.start)} 至 ${stamp(w.end)}'),
      for (final e in [...h.events]..sort((x, y) => x.start.compareTo(y.start)))
        if (visible(e.owner, e.start, e.end))
          ListTile(
            leading: Icon(Icons.circle, color: color(e.owner)),
            title: Text('${who(h, e.owner)} ${e.book} ${e.title}'),
            subtitle: Text(
              '${e.changed > 0 ? "已改期 " : ""}${e.day ? "全天 " : ""}${stamp(e.start)} 至 ${stamp(e.end)} ${e.place}',
            ),
            onTap: e.owner != ref || query.isNotEmpty
                ? null
                : () => setState(() {
                    key = e.key;
                    book = e.book;
                    title.text = e.title;
                    place.text = e.place;
                    start.text = stamp(e.start);
                    end.text = stamp(e.end);
                    day = e.day;
                    first = e.first;
                    second = e.second;
                    guests
                      ..clear()
                      ..addAll(e.guests.map((g) => g.ref));
                  }),
          ),
      if (query.isEmpty)
        TextTodo(
          key: ValueKey(roster(h)),
          home: h,
          busy: busy,
          onSave: (event) => save(h, event: event, checkRoster: true),
        ),
      if (query.isEmpty)
        ExpansionTile(
          title: Text(key.isEmpty ? '管理日历与事项' : '编辑事项与参与人'),
          children: editor(h),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      button(open ? '收起共享日历' : '共享日历', () {
        setState(() {
          open = !open;
          data = null;
          choose(null);
          query = '';
          search.clear();
        });
        if (open) load();
      }),
      if (open) ...[
        if (error.isNotEmpty) Text(error),
        button('联网刷新或重试', () => load()),
        if (data?.items.isEmpty == true) const Text('暂无可用家庭'),
        if (home case final h?) ...[
          ...view(h),
          commonPanel(h, busy, () => load()),
        ],
      ],
    ],
  );
}
