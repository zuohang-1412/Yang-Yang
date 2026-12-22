part of 'calendar.dart';

const _dayMs = 86400000;
const _east = 8 * 3600000;
int commonMonday() {
  final now = DateTime.now().toUtc().add(const Duration(hours: 8));
  return DateTime.utc(
        now.year,
        now.month,
        now.day - now.weekday + 1,
      ).millisecondsSinceEpoch -
      _east;
}

String _localTime(int ms) => DateTime.fromMillisecondsSinceEpoch(
  ms + _east,
  isUtc: true,
).toString().substring(0, 16);

mixin _Common on State<SharedCalendar> {
  String? partner;
  int? monday;
  CommonResult? result;
  bool expanded = false, writing = false;
  int sequence = 0;
  int offset = 0;
  String receipt = '';
  Slot? candidate;
  int proposed = 0;
  String planTitle = '';
  bool manual = false, editing = false;
  String? pendingPlan;
  bool canRetry = false;

  Future<void> validatePreview(CalendarHome h) async {
    final id = sequence;
    checking = id;
    try {
      if (manual &&
          await widget.verify() &&
          proposed >= DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      if (manual) throw StateError("expired");
      final request = CommonWeek(
        owner: h.selfRef,
        peer: partner!,
        monday: monday!,
        zone: 'Asia/Shanghai',
        action: 'check',
        revision: h.revision,
      );
      final reply = await widget.repo.authenticated(
        (a, t) => a.commonWeek(request, t),
      );
      if (await widget.verify() &&
          mounted &&
          id == sequence &&
          reply.confirmed &&
          reply.source == result?.source &&
          proposed >= DateTime.now().millisecondsSinceEpoch) {
        return;
      }
    } catch (_) {
      // A failed refresh must hide the old suggestion.
    } finally {
      if (checking == id) checking = null;
    }
    if (mounted && sequence == id && !writing) setState(invalidateWeek);
  }

  void preview(Slot s, bool byHand) {
    setState(() {
      candidate = s;
      manual = byHand;
      if (byHand) result = null;
      proposed = ((s.start + 59999) ~/ 60000) * 60000;
      planTitle = '个人安排';
      editing = byHand;
      receipt = '';
    });
  }

  Future<void> commitPlan(
    CalendarHome h,
    Future<void> Function() refresh, {
    bool probeOnly = false,
  }) async {
    if (probeOnly && pendingPlan == null) return;
    if (writing || (pendingPlan == null && (candidate == null || editing))) {
      return;
    }
    final id = sequence;
    bool valid() => mounted && sequence == id;
    final marker = pendingPlan;
    final original = marker != null && marker.startsWith('{')
        ? PersonalPlan.fromJson(jsonDecode(marker) as Map<String, dynamic>)
        : null;
    if (original != null && original.week.owner != h.selfRef) return;
    final check = marker != null && (!canRetry || probeOnly);
    final operation = pendingPlan ?? const Uuid().v4();
    final request = original != null
        ? PersonalPlan.fromJson({
            ...original.toJson(),
            'week': {
              ...original.week.toJson(),
              'action': check ? 'probe' : 'confirm',
            },
          })
        : PersonalPlan(
            week: CommonWeek(
              owner: h.selfRef,
              peer: partner ?? h.selfRef,
              monday: monday ?? commonMonday(),
              zone: 'Asia/Shanghai',
              action: check ? 'status' : 'confirm',
              revision: h.revision,
            ),
            operation: operation,
            source: manual ? '' : result?.source ?? '',
            manual: manual,
            title: planTitle,
            start: proposed,
            end: proposed + 1800000,
          );
    setState(() {
      writing = true;
      candidate = null;
      canRetry = false;
      receipt = '保存结果待核对';
    });
    try {
      if (!await widget.verify() || !valid()) return;
      if (marker == null) {
        final payload = jsonEncode(request.toJson());
        await widget.repo.planMarker(h.selfRef, payload);
        if (!valid()) return;
        pendingPlan = payload;
      }
      final (reply, session) = await widget.repo.authenticated(
        (a, t) async => (await a.personalPlan(request, t), t),
      );
      if (!valid() ||
          !await widget.verify() ||
          !valid() ||
          !await widget.repo.authenticated((a, t) async => session == t) ||
          !valid()) {
        if (valid()) setState(invalidateWeek);
        return;
      }
      if (check &&
          reply.source == 'retry' &&
          reply.confirmed &&
          !reply.saved &&
          original != null) {
        setState(() {
          canRetry = true;
          receipt =
              '尚未保存 · ${original.title} · ${_localTime(original.start)}（北京时间） · 仅本人可见';
        });
        return;
      }
      if (check && original == null && !reply.confirmed) return;
      await widget.repo.planMarker(h.selfRef, null);
      if (!valid()) return;
      pendingPlan = null;
      receipt = reply.saved
          ? '已加入个人日程，未发送邀请'
          : check
          ? '条件已变或原编号已关闭，请重新预览。撤权后停止操作'
          : '来源或时间已变化，请重新核对';
      await refresh();
    } catch (_) {
      if (valid()) setState(invalidateWeek);
    } finally {
      if (mounted) setState(() => writing = false);
    }
  }

  Widget planPreview(CalendarHome h, Slot s, Future<void> Function() refresh) {
    final finish = proposed + 1800000;
    return Column(
      children: [
        Text(manual ? '手动选时，未核对共同空闲' : '依据 · 与 $partner 的共同空闲'),
        Text(
          '原时间 · 本人无原事项（新增）\n原候选或手选范围 · ${_localTime(s.start)} 至 ${_localTime(s.end)}',
        ),
        Text('新时间 · ${_localTime(proposed)} 至 ${_localTime(finish)}（北京时间）'),
        Text(
          '写入日历 · ${h.books.isEmpty ? "个人" : const LineSplitter().convert(h.books).first}',
        ),
        Text('对象 · ${h.name} 的本人 ${h.selfRef}\n仅本人可见 · 不提醒 · 不通知对方，不发送邀请'),
        if (editing) ...[
          TextFormField(
            initialValue: planTitle,
            maxLength: 120,
            decoration: const InputDecoration(labelText: '个人日程标题'),
            onChanged: (v) => setState(() => planTitle = v),
          ),
          Wrap(
            children: [
              for (final n in [-1440, -30, 30, 1440])
                TextButton(
                  onPressed:
                      proposed + n * 60000 < s.start ||
                          finish + n * 60000 > s.end
                      ? null
                      : () => setState(() => proposed += n * 60000),
                  child: Text('${n > 0 ? "+" : ""}$n 分钟'),
                ),
            ],
          ),
          TextButton(
            onPressed: planTitle.trim().isEmpty
                ? null
                : () => setState(() => editing = false),
            child: const Text('返回预览'),
          ),
        ] else ...[
          Text('标题 · $planTitle'),
          TextButton(
            onPressed: () => setState(() => editing = true),
            child: const Text('修改候选'),
          ),
          TextButton(
            onPressed: () => commitPlan(h, refresh),
            child: const Text('确认加入个人日程'),
          ),
        ],
        TextButton(
          onPressed: () => setState(() => candidate = null),
          child: const Text('取消预览'),
        ),
      ],
    );
  }

  void invalidateWeek() {
    canRetry = false;
    candidate = null;
    planTitle = '';

    checking = null;
    sequence++;
    result = null;
  }

  void forgetWeek({bool collapse = false}) {
    invalidateWeek();
    receipt = '';
    if (!collapse) pendingPlan = null;
    offset = 0;
    partner = null;
    monday = null;
    expanded = false;
  }

  int? checking;

  Future<void> requestWeek(
    CalendarHome h,
    String action,
    Future<void> Function() refresh, {
    bool probeOnly = false,
  }) async {
    if (probeOnly && pendingPlan == null) return;
    if (writing) return;

    writing = action != 'check';
    final start = monday!, peer = partner!;
    setState(() {
      invalidateWeek();
      receipt = action == 'check' ? '' : '保存结果未核实，请刷新核对本人授权';
    });
    final id = sequence;
    if (!writing) checking = id;
    bool valid() => mounted && sequence == id && start >= commonMonday();
    final request = CommonWeek(
      owner: h.selfRef,
      peer: peer,
      monday: start,
      zone: 'Asia/Shanghai',
      action: action,
      revision: h.revision,
    );
    try {
      if (!await widget.verify() || !valid()) return;
      final (reply, session) = await widget.repo.authenticated(
        (a, t) async => (await a.commonWeek(request, t), t),
      );
      if (!valid() ||
          !await widget.repo.authenticated((a, t) async => session == t)) {
        return;
      }
      if (!valid() || !await widget.verify() || !valid()) return;
      if (action != 'check') {
        if (reply.saved) {
          receipt = '已保存，请以本人授权清单为准';
        }
        await refresh();
        return;
      }
      setState(() => result = reply);
    } catch (_) {
      if (valid()) setState(invalidateWeek);
    } finally {
      if (checking == id) checking = null;
      if (action != 'check' && mounted) setState(() => writing = false);
    }
  }

  Widget commonPanel(
    CalendarHome h,
    bool loading,
    Future<void> Function() refresh,
  ) {
    final start = commonMonday();
    final ready =
        partner != null &&
        h.people.any((p) => p.ref == partner) &&
        monday != null &&
        monday! >= start &&
        !loading &&
        !writing;
    return Column(
      children: [
        TextButton(
          onPressed: () => setState(() {
            if (expanded) {
              forgetWeek(collapse: true);
            } else {
              expanded = true;
            }
          }),
          child: const Text('找共同空闲时间'),
        ),
        if (!expanded && pendingPlan != null)
          const Text('个人日程待核对 · 打开共同空闲时间查询'),
        if (expanded) ...[
          const Text('只比对本家日历，按北京时间（UTC+8）。双方须选同一周。每次仅授权所选成员和周次，可分别撤回。'),
          for (final p in h.people)
            if (p.ref != h.selfRef)
              ChoiceChip(
                label: Text('与 ${p.name} · ${p.ref}'),
                selected: p.ref == partner,
                onSelected: (_) => setState(() {
                  invalidateWeek();
                  receipt = '';
                  partner = p.ref;
                }),
              ),
          if (writing)
            const Text('正在核对保存结果…')
          else if (receipt.isNotEmpty)
            Text(receipt),
          for (final g in h.grants)
            TextButton(
              onPressed: () => setState(() {
                invalidateWeek();
                receipt = '';
                partner = g.ref;
                monday = g.start;
                offset = (g.start - start) ~/ (7 * _dayMs);
              }),
              child: Text(
                '本人已授权 · ${g.ref} · ${_localTime(g.start).substring(0, 10)} 起一周',
              ),
            ),
          Wrap(
            children: [
              for (final n in [-1, 1])
                TextButton(
                  onPressed: offset + n < 0
                      ? null
                      : () => setState(() {
                          invalidateWeek();
                          receipt = '';
                          monday = null;
                          offset += n;
                        }),
                  child: Text(n < 0 ? '前一周' : '后一周'),
                ),
            ],
          ),
          for (final w in [start + offset * 7 * _dayMs])
            ChoiceChip(
              label: Text(
                '${_localTime(w).substring(0, 10)} 至 ${_localTime(w + 6 * _dayMs).substring(0, 10)}',
              ),
              selected: w == monday,
              onSelected: (_) => setState(() {
                invalidateWeek();
                receipt = '';
                monday = w;
              }),
            ),
          if (ready)
            Wrap(
              children: [
                for (final entry in const {
                  'allow': '同意所选周仅分享忙闲',
                  'check': '核对共同空闲',
                  'revoke': '撤回所选周对该成员的授权',
                }.entries)
                  TextButton(
                    onPressed: () => requestWeek(h, entry.key, refresh),
                    child: Text(entry.value),
                  ),
              ],
            ),
          if (pendingPlan != null && !writing && !loading)
            TextButton(
              onPressed: () => commitPlan(h, refresh),
              child: Text(canRetry ? '按原编号重试' : '按操作编号核对保存结果'),
            ),
          if (ready && pendingPlan == null && candidate != null)
            planPreview(h, candidate!, refresh),
          if (ready &&
              pendingPlan == null &&
              candidate == null &&
              monday! + 7 * _dayMs >
                  DateTime.now().millisecondsSinceEpoch + 1920000)
            TextButton(
              onPressed: () => preview(
                Slot(
                  ref: h.selfRef,
                  start: monday! > DateTime.now().millisecondsSinceEpoch
                      ? monday!
                      : DateTime.now().millisecondsSinceEpoch + 60000,
                  end: monday! + 7 * _dayMs,
                ),
                true,
              ),
              child: const Text('手动选时（不核对共同空闲）'),
            ),
          if (!ready || result?.confirmed != true)
            const Text('待确认')
          else if (result!.slots.isEmpty)
            const Text('该周暂无共同空闲')
          else
            for (final s in result!.slots) ...[
              Text('共同空闲 · ${_localTime(s.start)} 至 ${_localTime(s.end)}'),
              if (candidate == null &&
                  pendingPlan == null &&
                  s.end - ((s.start + 59999) ~/ 60000) * 60000 >= 1800000)
                TextButton(
                  onPressed: () => preview(s, false),
                  child: const Text('预览个人日程'),
                ),
            ],
        ],
      ],
    );
  }
}
