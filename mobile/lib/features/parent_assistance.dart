import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

bool assistanceExpired(AssistanceRequest draft, int now) =>
    draft.end <= now || draft.start < now - 300;

class AssistanceButton extends StatelessWidget {
  const AssistanceButton({this.family, super.key});
  final String? family;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(Icons.people_outline),
    label: Text(family == null ? '协助提醒' : '协助父母'),
    onPressed: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Assistance(family)),
    ),
  );
}

class _Assistance extends ConsumerStatefulWidget {
  const _Assistance(this.family);
  final String? family;
  @override
  ConsumerState<_Assistance> createState() => _Page();
}

class _Page extends ConsumerState<_Assistance> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  late final repo = ref.read(identityProvider);
  late String? family = widget.family;
  bool get reminders => widget.family == null;
  bool get active =>
      mounted &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  int sequence = 0;
  Timer? refresh, expiry;
  AssistanceBoard? board;
  List<LocalFamily> homes = [];
  bool busy = false, failed = false;
  String? recipient;
  String kind = '复诊', place = '门诊大厅';
  DateTime? date;
  int minutes = 60;
  AssistanceRequest? preview;
  Stopwatch serverAge = Stopwatch();
  bool expired(AssistanceRequest draft) =>
      board == null ||
      assistanceExpired(draft, board!.now + serverAge.elapsed.inSeconds);
  List<(int, int)>? times;
  int generation = 0;

  void clearDraft() {
    generation++;
    recipient = null;
    preview = null;
    times = null;
    date = null;
    minutes = 60;
    kind = '复诊';
    place = '门诊大厅';
  }

  Future<void> extract() async {
    final target = recipient;
    if (!active || target == null || busy) return;
    final ticket = ++generation;
    setState(() => times = null);
    try {
      final result = await repo
          .authenticated((api, token) async {
            final homes = await api.localFamilies(token);
            final member = homes.items
                .singleWhere((h) => h.familyId == family)
                .member;
            final calendars = await api.readCalendar(
              const CalendarSearch(query: ''),
              token,
            );
            final home = calendars.items.singleWhere(
              (h) => h.selfRef == member,
            );
            return {
              for (final e in home.events)
                if (e.owner == member &&
                    !e.day &&
                    e.start % 60000 == 0 &&
                    e.end % 60000 == 0 &&
                    e.end > e.start &&
                    e.end - e.start <= 86400000)
                  (e.start ~/ 1000, e.end ~/ 1000),
            }.toList()..sort((a, b) => a.$1.compareTo(b.$1));
          })
          .timeout(const Duration(seconds: 3));
      if (active && ticket == generation && board != null) {
        setState(
          () => times = result
              .where(
                (v) => v.$1 > board!.now && v.$1 <= board!.now + 365 * 86400,
              )
              .toList(),
        );
      }
    } catch (_) {
      if (active && ticket == generation) lock();
    }
  }

  void prepare() {
    if (!active || busy || board == null || recipient == null) return;
    final start = date == null
        ? board!.now
        : date!.millisecondsSinceEpoch ~/ 1000;
    generation++;
    times = null;
    setState(
      () => preview = AssistanceRequest(
        family: family!,
        action: 'invite',
        ref: const Uuid().v4(),
        recipient: recipient!,
        kind: kind,
        place: place,
        start: start,
        end: start + minutes * 60,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    load();
  }

  void cancel() {
    sequence++;
    refresh?.cancel();
    expiry?.cancel();
  }

  void lock() {
    cancel();
    setState(() {
      board = null;
      homes = [];
      busy = false;
      failed = true;
      clearDraft();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && active) {
      load();
    } else {
      lock();
    }
  }

  @override
  void dispose() {
    cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    super.dispose();
  }

  Future<void> load([AssistanceRequest? change]) async {
    if (!active) return;
    refresh?.cancel();
    final ticket = ++sequence;
    final watch = Stopwatch()..start();
    bool valid() => active && ticket == sequence;
    setState(() {
      busy = true;
      if (change != null) board = null;
    });
    try {
      if (family == null) {
        final data = await repo.authenticated((a, t) => a.localFamilies(t));
        if (!valid()) return;
        homes = data.items;
        if (homes.length == 1) family = homes.single.familyId;
      }
      if (family != null) {
        final data = await repo
            .authenticated(
              (a, t) => a.parentAssistance(
                change ?? AssistanceRequest(family: family!, action: 'list'),
                t,
              ),
            )
            .timeout(const Duration(seconds: 3));
        if (!valid()) return;
        if (watch.elapsedMilliseconds >= 3000) throw StateError('late');
        expiry?.cancel();
        serverAge = watch;
        board = data;
        if (change != null || !data.children.any((c) => c.ref == recipient)) {
          clearDraft();
        }
        // Never extend an existing display beyond server time, even during a stalled poll.
        var ttl = 4000;
        for (final item in data.items) {
          final left = (item.end - data.now) * 1000 - watch.elapsedMilliseconds;
          if (left < ttl) ttl = left;
        }
        if (ttl <= 0) board = null;
        expiry = Timer(Duration(milliseconds: ttl.clamp(1, 4000)), () {
          if (mounted) {
            setState(() {
              board = null;
              clearDraft();
            });
          }
        });
      }
      failed = false;
    } catch (_) {
      if (!valid()) return;
      board = null;
      homes = [];
      failed = true;
      clearDraft();
    } finally {
      if (valid()) {
        setState(() => busy = false);
        if (family != null) refresh = Timer(const Duration(seconds: 2), load);
      }
    }
  }

  String display(int seconds) =>
      DateTime.fromMillisecondsSinceEpoch(seconds * 1000)
          .toString()
          .substring(0, 16);
  Widget action(Arrangement a, String title, String op) => TextButton(
    onPressed: busy
        ? null
        : () =>
              load(AssistanceRequest(family: family!, action: op, ref: a.ref)),
    child: Text(title),
  );
  Future<void> pick() async {
    final ticket = ++generation;
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: date ?? now,
    );
    if (day == null || ticket != generation || !mounted || !active) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (time != null && ticket == generation && active) {
      setState(
        () => date = DateTime(
          day.year,
          day.month,
          day.day,
          time.hour,
          time.minute,
        ),
      );
    }
  }

  Widget options(
    List<String> values,
    String? selected,
    ValueChanged<String> choose,
  ) => Wrap(
    spacing: 8,
    children: [
      for (final v in values)
        ChoiceChip(
          label: Text(v),
          selected: v == selected,
          onSelected: (_) => setState(() {
            generation++;
            choose(v);
          }),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final data = board;
    final items =
        data?.items
            .where(
              (a) =>
                  !reminders ||
                  (!a.outgoing &&
                      a.state == 'accepted' &&
                      a.start <= data.now &&
                      data.now < a.end),
            )
            .toList() ??
        [];
    return Scaffold(
      appBar: AppBar(
        title: Text(reminders ? '协助提醒' : '协助父母'),
        actions: [
          IconButton(
            tooltip: '重新核对',
            onPressed: active ? () => load() : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              reminders
                  ? '只显示已接受、正在进行的协助。不会发送系统通知。'
                  : '只约一次时间和地点。资料仍由本人管理，停止协助不改变亲子关系。',
            ),
            if (failed) const Text('暂时无法核对，请联网刷新，确认结果后再操作。'),
            if (family == null)
              for (final h in homes)
                TextButton(
                  onPressed: () {
                    family = h.familyId;
                    load();
                  },
                  child: Text(h.name),
                ),
            if (data != null) ...[
              if (items.isEmpty) const Text('暂无协助安排'),
              for (final a in items)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${a.kind} · ${a.place}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(a.name),
                        Text('${display(a.start)} 至 ${display(a.end)}'),
                        Text(
                          a.state == 'pending'
                              ? '待确认'
                              : a.start > data.now
                              ? '已约好'
                              : '协助中',
                        ),
                        if (!reminders)
                          Wrap(
                            children: [
                              if (a.state == 'accepted')
                                action(a, '停止协助', 'stop')
                              else if (a.outgoing)
                                action(a, '撤回邀请', 'withdraw')
                              else ...[
                                action(a, '接受协助邀请', 'accept'),
                                action(a, '拒绝', 'reject'),
                              ],
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              if (!reminders && data.children.isNotEmpty) ...[
                const Divider(),
                if (preview case final draft?) ...[
                  const Text('本机草稿 · 尚未发送'),
                  Text(
                    data.children
                        .singleWhere((c) => c.ref == draft.recipient)
                        .name,
                  ),
                  Text('${draft.kind} · ${draft.place}'),
                  Text('${display(draft.start)} 至 ${display(draft.end)}'),
                  const Text('只发送以上安排。对方接受后才接手，双方都能停止。'),
                  TextButton(
                    onPressed: () => setState(() => preview = null),
                    child: const Text('修改邀请'),
                  ),
                  TextButton(
                    onPressed: () => setState(clearDraft),
                    child: const Text('取消草稿'),
                  ),
                  if (expired(draft)) const Text('时段已失效，请点「修改邀请」重新选择时间。'),
                  FilledButton(
                    onPressed: busy || expired(draft)
                        ? null
                        : () {
                            if (!active ||
                                busy ||
                                preview != draft ||
                                expired(draft)) {
                              if (active) setState(() {});
                              return;
                            }
                            clearDraft();
                            load(draft);
                          },
                    child: const Text('确认邀请一次'),
                  ),
                ] else ...[
                  const Text('邀请成年子女'),
                  for (final c in data.children)
                    ChoiceChip(
                      label: Text(c.name),
                      selected: recipient == c.ref,
                      onSelected: (_) => setState(() {
                        clearDraft();
                        recipient = c.ref;
                      }),
                    ),
                  if (recipient != null) ...[
                    TextButton(
                      onPressed: busy ? null : extract,
                      child: const Text('请助手从本人日历取时'),
                    ),
                    const Text('仅列出本家本人未来一年内的非全天时段，地点和事项请自行选择。也可手填。'),
                    if (times?.isEmpty == true) const Text('暂无可用时段'),
                    for (final slot in times ?? <(int, int)>[]) ...[
                      Text('${display(slot.$1)} 至 ${display(slot.$2)}'),
                      TextButton(
                        onPressed: () => setState(() {
                          generation++;
                          date = DateTime.fromMillisecondsSinceEpoch(
                            slot.$1 * 1000,
                          );
                          minutes = (slot.$2 - slot.$1) ~/ 60;
                          times = null;
                        }),
                        child: const Text('采用此时段'),
                      ),
                    ],
                    options(['复诊', '采购', '陪伴'], kind, (v) {
                      kind = v;
                      place = {'复诊': '门诊大厅', '采购': '超市入口', '陪伴': '小区门口'}[v]!;
                    }),
                    options(
                      ['门诊大厅', '超市入口', '小区门口', '公园正门', '家中'],
                      place,
                      (v) => place = v,
                    ),
                    TextButton(
                      onPressed: pick,
                      child: Text(
                        date == null
                            ? '现在开始 · 更改时间'
                            : date.toString().substring(0, 16),
                      ),
                    ),
                    options(
                      ['30 分钟', '60 分钟', '120 分钟'],
                      '$minutes 分钟',
                      (v) => minutes = int.parse(v.split(' ').first),
                    ),
                    Text('本次 $minutes 分钟'),
                    FilledButton(
                      onPressed: busy ? null : prepare,
                      child: const Text('预览邀请'),
                    ),
                    TextButton(
                      onPressed: () => setState(clearDraft),
                      child: const Text('取消草稿'),
                    ),
                  ],
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}
