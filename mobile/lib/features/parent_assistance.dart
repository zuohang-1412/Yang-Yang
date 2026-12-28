import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';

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
  String nonce = const Uuid().v4();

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
      recipient = null;
      date = null;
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
        board = data;
        if (change != null || !data.children.any((c) => c.ref == recipient)) {
          recipient = null;
          nonce = const Uuid().v4();
        }
        // Never extend an existing display beyond server time, even during a stalled poll.
        var ttl = 4000;
        for (final item in data.items) {
          final left = (item.end - data.now) * 1000 - watch.elapsedMilliseconds;
          if (left < ttl) ttl = left;
        }
        if (ttl <= 0) board = null;
        expiry = Timer(Duration(milliseconds: ttl.clamp(1, 4000)), () {
          if (mounted) setState(() => board = null);
        });
      }
      failed = false;
    } catch (_) {
      if (!valid()) return;
      board = null;
      homes = [];
      failed = true;
      recipient = null;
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
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: date ?? now,
    );
    if (day == null || !mounted || !active) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (time != null && active) {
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
            nonce = const Uuid().v4();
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
                const Text('邀请成年子女'),
                for (final c in data.children)
                  ChoiceChip(
                    label: Text(c.name),
                    selected: recipient == c.ref,
                    onSelected: (_) => setState(() {
                      recipient = c.ref;
                      nonce = const Uuid().v4();
                    }),
                  ),
                if (recipient != null) ...[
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
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () {
                            final start = date == null
                                ? data.now
                                : date!.millisecondsSinceEpoch ~/ 1000;
                            load(
                              AssistanceRequest(
                                family: family!,
                                action: 'invite',
                                ref: nonce,
                                recipient: recipient!,
                                kind: kind,
                                place: place,
                                start: start,
                                end: start + minutes * 60,
                              ),
                            );
                          },
                    child: const Text('确认邀请一次'),
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}
