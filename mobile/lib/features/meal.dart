part of 'calendar.dart';

List<String> mealRows(
  MealTimes times,
  Map<String, String> names,
  int start,
  int end,
) {
  final cuts = <int>{start, end};
  for (final s in [...times.allowed, ...times.available]) {
    for (final t in [s.start, s.end]) {
      if (t > start && t < end) cuts.add(t);
    }
  }
  final points = cuts.toList()..sort();
  final rows = <String>[];
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    String state(String ref) {
      bool covers(Slot s) => s.ref == ref && s.start <= a && s.end >= b;
      if (!times.allowed.any(covers)) return '未知';
      return times.available.any(covers) ? '空闲' : '忙';
    }

    final states = names.keys.map(state).toList();
    final summary = states.contains('忙')
        ? '有人忙'
        : states.contains('未知')
        ? '待核对'
        : '均空闲';
    String clock(int v) =>
        DateTime.fromMillisecondsSinceEpoch(v).toString().substring(11);
    rows.add(
      '${clock(a)} – ${clock(b)} · $summary\n${names.entries.map((e) => "${e.value} · ${state(e.key)}").join("\n")}',
    );
  }
  return rows;
}

mixin _Meal on State<SharedCalendar> {
  bool planning = false;
  final households = <String>{};
  final mealGuests = <String, String>{};
  MealTimes? times;
  ScheduleCard? mealCard;
  String? mealRef;
  DateTime dinner = DateTime.now().add(const Duration(days: 1));
  int hour = 18;
  DateTime get mealStart =>
      DateTime(dinner.year, dinner.month, dinner.day, hour);
  void clearMeal() {
    dinner = DateTime.now().add(const Duration(days: 1));
    hour = 18;
    planning = false;
    households.clear();
    mealGuests.clear();
    mealCard = null;
    mealRef = null;
    times = null;
  }

  List<Widget> mealPanel(
    Calendars calendars,
    bool disabled,
    VoidCallback compare,
    Future<void> Function(String, String) invite,
  ) {
    final start = mealStart;
    final names = <String, String>{
      for (final h in calendars.items)
        for (final p in h.people)
          if (mealGuests[p.ref] == h.selfRef)
            p.ref: '${h.name} · ${p.name} · ${p.ref.substring(0, 5)}',
    };
    void change(VoidCallback fn) => setState(() {
      mealCard = null;
      mealRef = null;
      times = null;
      fn();
    });
    return [
      TextButton(
        onPressed: disabled
            ? null
            : () => change(() {
                if (planning) {
                  clearMeal();
                } else {
                  planning = true;
                }
              }),
        child: Text(planning ? '收起聚餐比对' : '为跨家聚餐挑时间'),
      ),
      if (planning) ...[
        const Text(
          '比对需至少选两个家庭，每家勾选具体家人。邀请可单选一人。只比对所选家人在该家的忙闲，未授权为未知。比对不会发送邀请。',
        ),
        for (final h in calendars.items) ...[
          CheckboxListTile(
            title: Text('参加 · ${h.name} · ${h.selfRef.substring(0, 5)}'),
            value: households.contains(h.selfRef),
            onChanged: disabled
                ? null
                : (v) => change(() {
                    if (v == true) {
                      households.add(h.selfRef);
                    } else {
                      households.remove(h.selfRef);
                      mealGuests.removeWhere((_, home) => home == h.selfRef);
                    }
                  }),
          ),
          if (households.contains(h.selfRef))
            for (final p in h.people.where((p) => p.ref != h.selfRef))
              CheckboxListTile(
                title: Text('${p.name} · ${p.ref}'),
                value: mealGuests.containsKey(p.ref),
                onChanged: disabled
                    ? null
                    : (v) => change(() {
                        if (v == true) {
                          mealGuests[p.ref] = h.selfRef;
                        } else {
                          mealGuests.remove(p.ref);
                        }
                      }),
              ),
        ],
        Text('本地时间 · ${stamp(start.millisecondsSinceEpoch)} 起两小时'),
        Wrap(
          children: [
            TextButton(
              onPressed: disabled
                  ? null
                  : () async {
                      final date = await showDatePicker(
                        context: context,
                        initialDate: dinner,
                        firstDate: DateTime.now(),
                        lastDate: DateTime(2100),
                      );
                      if (mounted && planning && date != null) {
                        change(() => dinner = date);
                      }
                    },
              child: const Text('选日期'),
            ),
            DropdownButton<int>(
              value: hour,
              items: [
                for (int i = 6; i <= 21; i++)
                  DropdownMenuItem(value: i, child: Text('$i 时')),
              ],
              onChanged: disabled ? null : (v) => change(() => hour = v!),
            ),
            TextButton(
              onPressed:
                  disabled ||
                      households.length < 2 ||
                      !mealGuests.values.toSet().containsAll(households) ||
                      names.length != mealGuests.length
                  ? null
                  : compare,
              child: const Text('比对忙闲'),
            ),
          ],
        ),
        if (times case final t?)
          for (final row in mealRows(
            t,
            names,
            start.millisecondsSinceEpoch,
            start.add(const Duration(hours: 2)).millisecondsSinceEpoch,
          ))
            Text(row),
        if (names.isNotEmpty && names.length == mealGuests.length) ...[
          const Text('逐人邀请 · 每次只发给一位家人'),
          for (final ref in names.keys) ...[
            Text(names[ref]!),
            TextButton(
              onPressed: disabled ? null : () => invite(ref, ''),
              child: Text('核对聚餐邀请 · $ref'),
            ),
            if (mealRef == ref && mealCard != null) ...[
              Text('${mealCard!.sender} → ${mealCard!.recipient}'),
              Text(
                '双方仅可见上述账号和聚餐正文 · ${mealCard!.title} · ${stamp(mealCard!.start)} 至 ${stamp(mealCard!.end)}',
              ),
              if (mealCard!.state == 'preview') ...[
                const Text('本人发起，已核对家庭成员及转交资格。不会附带他人日程、忙闲或名单。'),
                TextButton(
                  onPressed: disabled
                      ? null
                      : () => invite(ref, mealCard!.token),
                  child: const Text('确认只发给此人'),
                ),
                TextButton(
                  onPressed: disabled
                      ? null
                      : () => setState(() => mealCard = null),
                  child: const Text('取消聚餐邀请预览'),
                ),
              ] else
                Text(
                  '${mealCard!.state == "pending" ? "已发送" : "已处理，请在该家查回执"} · ${mealCard!.recipient}',
                ),
            ],
          ],
        ],
      ],
    ];
  }
}
