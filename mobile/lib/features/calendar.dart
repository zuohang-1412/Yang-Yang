import 'lock_entry.dart';
import 'repeat_page.dart';
import 'family/presentation/wishes.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show MethodChannel, Uint8List;

import '../api/transport.dart' show ApiFailure;

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
part "text_todo.dart";
part 'today_sources.dart';
part 'common_week.dart';
part 'meal.dart';
part 'discussion.dart';
part 'list_board.dart';
part 'departures.dart';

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
  if (category == 0)
    for (final h in data.items)
      for (final e in h.events)
        if (e.notice.isNotEmpty)
          'discussion:${h.selfRef}:${e.thread}:${e.notice}',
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
  const SharedCalendar({
    super.key,
    required this.repo,
    required this.verify,
    this.onOpen,
    this.onScopeChange,
    this.initiallyOpen = false,
    this.initialMember,
    this.initialDate,
  });
  final VoidCallback? onOpen, onScopeChange;
  final bool initiallyOpen;
  final String? initialMember;
  final DateTime? initialDate;
  final IdentityRepository repo;
  final Future<bool> Function() verify;
  @override
  State<SharedCalendar> createState() => _CalendarState();
}

class _CalendarState extends State<SharedCalendar>
    with WidgetsBindingObserver, _Common, _Meal {
  Calendars? data;
  bool personal = false, reading = false, needsChoice = false;

  void switchScope(CalendarHome? target) {
    widget.onScopeChange?.call();
    choose(target);
    needsChoice = false;
    personal = target == null;
    search.clear();
    query = '';
    data = null;
    load();
  }

  List<Widget> overview(Calendars calendars) {
    final mine = <Widget>[], shared = <Widget>[];
    for (final h in calendars.items) {
      final rows = [...h.events]..sort((a, b) => a.start.compareTo(b.start));
      final source = '${h.name} · ${h.selfRef.substring(0, 5)}';
      final guests = rows.where((e) => e.owner != h.selfRef);
      if (guests.isNotEmpty) shared.add(Text('$source · ${guests.length} 项'));
      for (final e in rows) {
        final own = e.owner == h.selfRef;
        (own ? mine : shared).add(
          ListTile(
            title: Text(e.title),
            subtitle: Text(
              '${own ? "$source · ${e.book}" : who(h, e.owner)} · ${stamp(e.start)} 至 ${stamp(e.end)}',
            ),
          ),
        );
      }
    }
    return [
      field(search, '在个人视图查标题'),
      button('搜索', () {
        query = search.text.trim();
        load();
      }),
      button('清除搜索', () {
        search.clear();
        query = '';
        load();
      }),
      if (busy)
        const Text('正在核对权限')
      else ...[
        Text('我的日程 · ${mine.length} 项'),
        ...mine,
        const Text('家人共享'),
        ...shared,
        if (shared.isEmpty) const Text('暂无获准查看的共享日程'),
      ],
    ];
  }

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
    date = widget.initialDate ?? date;
    if (widget.initiallyOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => open = true);
        unawaited(load());
      });
    }
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(closeSession);

    timer = Timer.periodic(const Duration(seconds: 20), (_) async {
      if (!open || busy || data == null || writing || checking != null) {
        return;
      }
      if (inbox != null && home != null) {
        final old = invitePreview;
        await invitations(home!);
        if (mounted &&
            old != null &&
            inbox?.cards.any((c) => c.token == old && c.state == 'preview') ==
                true) {
          setState(() => invitePreview = old);
        }
      }
      if (!mounted || busy || data == null) return;
      if (canRetry && home != null) {
        await commitPlan(home!, () => load(), probeOnly: true);
        return;
      }
      if (candidate != null && home != null) {
        await validatePreview(home!);
        return;
      }
      final recheck = result != null;
      final before = (ref, partner, monday);
      final expected = sequence + 1;
      await load(null, null, true);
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

  void closeSession() => setState(() {
    generation++;
    busy = reading = personal = open = false;
    data = null;
    choose(null);
    query = error = '';
    search.clear();
  });

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(closeSession);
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
      inbox = null;
      invitePreview = null;
      generation++;
      forgetWeek();
      setState(() {
        data = null;
        busy = false;
      });
    }
  }

  ScheduleBox? inbox;
  String? invitePreview;
  String inviteResult = '';
  String? retryInvite;
  static const actions = {
    'send': '发送',
    'withdraw': '撤回',
    'accept': '接受',
    'decline': '拒绝',
  };
  String inviteKey(CalendarHome h) => 'invite.${h.selfRef}';

  Future<void> invitations(
    CalendarHome h, [
    String action = 'read',
    String token = '',
  ]) async {
    if (busy || ref != h.selfRef) return;
    final id = ++generation;
    bool active() => mounted && generation == id && ref == h.selfRef;
    Future<bool> verified() async {
      if (!active()) return false;
      if (!await widget.verify()) throw StateError('identity');
      return active();
    }

    setState(() {
      busy = true;
      if (action != 'read') {
        inbox = null;
        invitePreview = null;
      }
      error = '';
    });
    try {
      if (!await verified()) return;
      final key = inviteKey(h);
      final pending = await widget.repo.pendingOperation(key);
      if (!await verified()) return;
      if (action != 'read') {
        if (pending != null &&
            (pending != retryInvite || pending != '$action:$token')) {
          throw StateError('check first');
        }
        await widget.repo.planMarker(key, '$action:$token');
        if (!await verified()) return;
      }
      final result = await widget.repo.authenticated(
        (a, t) => a.scheduleInvitations(
          ScheduleRequest(owner: h.selfRef, action: action, token: token),
          t,
        ),
      );
      if (!await verified()) return;
      var message = '';
      String? retry;
      if (pending != null || action != 'read') {
        final parts = (pending ?? '$action:$token').split(':');
        final card = result.cards
            .where((c) => c.token == parts.last)
            .firstOrNull;
        final state = card?.state;
        final expected = const {
          'send': 'preview',
          'withdraw': 'pending',
          'accept': 'pending',
          'decline': 'pending',
        }[parts.first];
        message = state == expected
            ? '未完成，请核对原邀请后按原编号重试'
            : state == null || state == 'expired'
            ? '原邀请或权限已变化，已停止，请重新预览'
            : '已核对，请以邀请状态为准。更正请回日历或邀请处理';
        if (state == expected && expected != null) {
          retry = pending;
        } else {
          await widget.repo.planMarker(key, null);
        }
        if (!await verified()) return;
      }
      setState(() {
        retryInvite = retry;
        inviteResult = message;
        inbox = result;
      });
      if (action == 'accept') await load();
    } catch (_) {
      if (active()) {
        setState(() {
          inbox = null;
          invitePreview = null;
          retryInvite = null;
          inviteResult = '';
          error = '邀请待核对 · 无法确认结果，请联网查回执。来源或成员变化时请重新核对。';
        });
      }
    } finally {
      if (active()) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  List<Widget> invitationView(CalendarHome h) {
    final box = inbox;
    const states = {
      'expired': '已失效',
      'pending': '待回应',
      'accepted': '已接受',
      'declined': '已拒绝',
      'withdrawn': '已撤回',
    };
    return [
      button('邀请家人参与 · 查回执', () => invitations(h)),
      if (inviteResult.isNotEmpty) Text(inviteResult),
      if (box != null) ...[
        Text('家庭 ${box.family} · 本人成员编号 ${h.selfRef}'),
        if (box.cards.isEmpty) const Text('没有邀请或可邀请的个人事项'),
        for (final c in box.cards.where(
          (c) => retryInvite == null || retryInvite!.endsWith(':${c.token}'),
        ))
          if (retryInvite == null &&
              c.state == 'preview' &&
              invitePreview != c.token)
            button(
              '${c.title} · ${stamp(c.start)} · 核对 ${c.recipient}',
              () => setState(() => invitePreview = c.token),
            )
          else ...[
            Text(
              '${states[c.state] ?? "发送前核对"} · ${c.sender} → ${c.recipient}',
            ),
            Text(
              '双方可见 · ${c.title} · ${c.place.isEmpty ? "未填地点" : c.place}\n${stamp(c.start)} 至 ${stamp(c.end)} ${c.day ? "全天" : ""}',
            ),
            if (retryInvite case final String original)
              button(
                '按原编号重试${actions[original.split(':').first]}邀请',
                () => invitations(h, original.split(':').first, c.token),
              )
            else if (c.state == 'preview') ...[
              button('确认发送邀请', () => invitations(h, 'send', c.token)),
              button('取消邀请预览', () => setState(() => invitePreview = null)),
            ],
            if (retryInvite == null && c.state == 'pending' && c.incoming) ...[
              button('接受并加入我的日程', () => invitations(h, 'accept', c.token)),
              button('拒绝邀请', () => invitations(h, 'decline', c.token)),
              button('稍后处理', () => setState(() => inbox = null)),
            ],
            if (retryInvite == null && c.state == 'pending' && !c.incoming)
              button('撤回邀请', () => invitations(h, 'withdraw', c.token)),
          ],
        button(
          '收起邀请',
          () => setState(() {
            inbox = null;
            invitePreview = null;
          }),
        ),
      ],
    ];
  }

  void reset() {
    inbox = null;
    invitePreview = null;
    key = '';
    book = '';
    guests.clear();
    day = false;
    first = second = 0;
    for (final c in [name, title, place, start, end]) {
      c.clear();
    }
  }

  Future<void> inviteMeal(String target, String token) async {
    final id = ++generation;
    final body = MealInvitation(
      ref: target,
      owner: mealGuests[target]!,
      start: mealStart.millisecondsSinceEpoch,
      token: token,
    );
    setState(() {
      busy = true;
      reading = token.isEmpty;
      mealCard = null;
      error = '';
    });
    Future<bool> verified() async {
      if (!mounted || generation != id) return false;
      final ok = await widget.verify();
      if (!mounted || generation != id) return false;
      if (!ok) closeSession();
      return ok;
    }

    try {
      if (!await verified()) return;
      final card = await widget.repo.authenticated(
        (a, t) => a.mealInvite(body, t),
      );
      if (!await verified()) return;
      setState(() {
        mealCard = card;
        mealRef = target;
      });
    } catch (_) {
      if (mounted && id == generation) {
        setState(() {
          clearMeal();
          data = null;
          error = '请重新核对成员、转交资格和邀请回执，不会自动改发';
        });
      }
    } finally {
      if (mounted && id == generation) {
        setState(() {
          busy = reading = false;
        });
      }
    }
  }

  Future<void> compareMeal() async {
    final id = ++generation;
    setState(() {
      busy = reading = true;
      mealCard = null;
      times = null;
      error = '';
    });
    try {
      final selection = MealSelection(
        start: mealStart.millisecondsSinceEpoch,
        end: mealStart.add(const Duration(hours: 2)).millisecondsSinceEpoch,
        guests: [
          for (final e in mealGuests.entries)
            MealGuest(owner: e.value, ref: e.key),
        ],
      );
      if (!await widget.verify() || !mounted || id != generation) {
        throw StateError('session');
      }
      final answer = await widget.repo.authenticated(
        (a, t) => a.mealTimes(selection, t),
      );
      if (!await widget.verify()) throw StateError('session');
      if (mounted && id == generation) setState(() => times = answer);
    } catch (_) {
      if (mounted && id == generation) {
        setState(() {
          clearMeal();
          data = null;
          error = '无法核对忙闲，请联网刷新后重新选择';
        });
      }
    } finally {
      if (mounted && id == generation) {
        setState(() {
          busy = reading = false;
        });
      }
    }
  }

  void choose(CalendarHome? h) {
    clearMeal();
    forgetWeek();
    retryInvite = null;
    inviteResult = '';
    reset();
    ref = h?.selfRef;
    snapshot = h == null ? null : (h.selfRef, h.revision);
    selected.clear();
    if (h != null) selected.addAll(h.people.map((p) => p.ref));
  }

  Future<void> load([
    CalendarEdit? edit,
    CalendarHome? expected,
    bool keepInbox = false,
  ]) async {
    final compare = planning && times != null;
    times = null;
    if (!keepInbox) {
      inbox = null;
      invitePreview = null;
    }
    invalidateWeek();
    final id = ++generation;
    setState(() {
      busy = true;
      reading = edit == null;
      error = '';
    });
    try {
      if (!await widget.verify()) throw StateError('session');
      if (!mounted || id != generation) return;
      if (expected != null) {
        final latest = await widget.repo.authenticated(
          (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
        );
        if (!mounted || id != generation) return;
        if (!await widget.verify()) throw StateError('session');
        if (!mounted || id != generation) return;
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
      if (!mounted || id != generation) return;
      if (!await widget.verify()) throw StateError('session');
      if (!mounted || id != generation) return;
      final markers = {
        for (final item in result.items)
          item.selfRef: await widget.repo.pendingOperation(item.selfRef),
      };
      final pendingInvites = {
        for (final item in result.items)
          item.selfRef: await widget.repo.pendingOperation(inviteKey(item)),
      };
      if (!mounted || id != generation) return;
      setState(() {
        if (planning &&
            data?.items.map(roster).join() != result.items.map(roster).join()) {
          clearMeal();
        }
        data = result;
        final live = home;
        if (live != null && snapshot != (live.selfRef, live.revision)) {
          reset();
          snapshot = (live.selfRef, live.revision);
          if (edit == null) error = "日历已更新，已清空旧表单，请重新核对";
        }
        if (!personal && home == null) {
          if (ref != null) {
            needsChoice = true;
            choose(null);
            query = '';
            search.clear();
          } else if (!needsChoice) {
            final target = widget.initialMember;
            choose(
              target == null
                  ? result.items.firstOrNull
                  : result.items.where((h) => h.selfRef == target).firstOrNull,
            );
          }
        }
        pendingPlan = markers[ref];
        if (pendingInvites[ref] != null && inbox == null) {
          inviteResult = '邀请待核对，请查回执';
        }
        if (edit != null) reset();
      });
      if (compare && planning) await compareMeal();
    } catch (_) {
      if (mounted && id == generation) {
        setState(() {
          data = null;
          inbox = null;
          invitePreview = null;
          error = '离线操作待核对 · 未能确认最新权限或保存结果，请联网重试并核对日历';
        });
      }
    } finally {
      if (mounted && id == generation) {
        setState(() {
          busy = reading = false;
        });
      }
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
    final original = h.events
        .where((e) => e.owner == h.selfRef && e.key == key)
        .firstOrNull;
    if (key.isEmpty) key = const Uuid().v4();
    save(
      h,
      event: Appointment(
        steps: original?.steps ?? const [],
        priority: original?.priority ?? 0,
        tag: original?.tag ?? '',
        stage: original?.stage ?? 0,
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
      button('清单与看板', () async {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ListBoard(
              repo: widget.repo,
              member: h.selfRef,
              verify: widget.verify,
            ),
          ),
        );
        if (mounted && home?.selfRef == h.selfRef) load();
      }),
      ...invitationView(h),
      if (selected.contains(h.selfRef))
        WishesPage(
          widget.repo,
          key: ValueKey(h.selfRef),
          member: h.selfRef,
          range: (a, b),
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
      if (query.isEmpty)
        button(
          '重复安排',
          () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => RepeatPage(widget.repo)),
          ),
        ),
      const Text('本地时间 · 未授权时段未知，不能视为空闲'),
      for (final w in h.slots)
        if (visible(w.ref, w.start, w.end))
          Text('${who(h, w.ref)} 空闲 ${stamp(w.start)} 至 ${stamp(w.end)}'),
      for (final e in [...h.events]..sort((x, y) => x.start.compareTo(y.start)))
        if (visible(e.owner, e.start, e.end))
          ListTile(
            trailing: e.owner == ref && query.isEmpty
                ? IconButton(
                    tooltip: '重复此安排',
                    icon: const Icon(Icons.repeat),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RepeatPage(
                          widget.repo,
                          source: eventSource(h, e),
                          start: DateTime.fromMillisecondsSinceEpoch(e.start),
                        ),
                      ),
                    ),
                  )
                : null,
            leading: IconButton(
              tooltip: '事项讨论',
              icon: Icon(Icons.forum_outlined, color: color(e.owner)),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => EventDiscussion(
                    home: h,
                    event: e,
                    repo: widget.repo,
                    verify: widget.verify,
                  ),
                ),
              ),
            ),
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
      if (!open || !widget.initiallyOpen)
        button(open ? '收起共享日历' : '共享日历', () {
          if (!open) widget.onOpen?.call();
          setState(() {
            generation++;
            busy = reading = personal = false;
            needsChoice = false;
            open = !open;
            data = null;
            choose(null);
            query = '';
            search.clear();
          });
          if (open) load();
        }),
      if (open) ...[
        if (needsChoice) const Text('家庭权限已变化，请重新选择范围'),
        if (error.isNotEmpty) Text(error),
        button('联网刷新或重试', () => load()),
        if (data?.items.isEmpty == true) const Text('暂无可用家庭'),
        if (data case final calendars?)
          Wrap(
            children: [
              ChoiceChip(
                label: const Text('个人视图'),
                selected: personal,
                onSelected: writing || (busy && !reading)
                    ? null
                    : (_) => switchScope(null),
              ),
              for (final x in calendars.items)
                ChoiceChip(
                  label: Text('${x.name} · ${x.selfRef.substring(0, 5)}'),
                  selected: ref == x.selfRef,
                  onSelected: writing || (busy && !reading)
                      ? null
                      : (_) => switchScope(x),
                ),
            ],
          ),
        if (personal && data != null) ...[
          ...mealPanel(data!, busy, compareMeal, inviteMeal),
          ...overview(data!),
        ],
        if (home case final h?) ...[
          ValueListenableBuilder(
            valueListenable: IdentityRepository.receiptScope,
            builder: (_, scope, _) => _Departures(
              key: ValueKey(('departures', roster(h), scope)),
              home: h,
              repo: widget.repo,
              verify: widget.verify,
            ),
          ),
          ...view(h),
          commonPanel(h, busy, () => load()),
        ],
      ],
    ],
  );
}
