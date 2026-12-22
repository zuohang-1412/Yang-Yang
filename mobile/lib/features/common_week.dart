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
  void invalidateWeek() {
    checking = null;
    sequence++;
    result = null;
  }

  void forgetWeek() {
    invalidateWeek();
    receipt = '';
    offset = 0;
    partner = null;
    monday = null;
    expanded = false;
  }

  int? checking;

  Future<void> requestWeek(
    CalendarHome h,
    String action,
    Future<void> Function() refresh,
  ) async {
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
              forgetWeek();
            } else {
              expanded = true;
            }
          }),
          child: const Text('找共同空闲时间'),
        ),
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
            const Text('正在保存授权…')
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
          if (!ready || result?.confirmed != true)
            const Text('待确认')
          else if (result!.slots.isEmpty)
            const Text('该周暂无共同空闲')
          else
            for (final s in result!.slots)
              Text('共同空闲 · ${_localTime(s.start)} 至 ${_localTime(s.end)}'),
        ],
      ],
    );
  }
}
