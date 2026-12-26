import 'dart:async';
import 'dart:convert';

import '../api/client.g.dart';
import '../api/transport.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'medicine_link.dart';
import 'medication_plan.dart';
import 'medication_alert.dart';

bool nearbyMedication(DateTime a, DateTime b) =>
    a.difference(b).abs() <= const Duration(minutes: 30);

class MedicationPage extends StatefulWidget {
  const MedicationPage(this.repo, this.target, this.label, {super.key});
  final IdentityRepository repo;
  final String target, label;
  @override
  State<MedicationPage> createState() => _MedicationState();
}

class _MedicationState extends State<MedicationPage>
    with WidgetsBindingObserver {
  final name = TextEditingController(), time = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value,
      scope = IdentityRepository.receiptScope.value;
  int generation = 0;
  bool busy = false, closed = false, ready = false;
  String message = '';
  List<Map<String, dynamic>> rows = [];
  List<MedicationFact> shared = [];
  Timer? refresh;
  final planName = TextEditingController(), clocks = TextEditingController();
  String snapshotPlan = '{}';
  MedicationPlan plan = MedicationPlan({});
  bool planning = false;
  DateTime? selectedDay;
  void changePlan(void Function() edit) {
    try {
      edit();
      MedicationAlert.clear();
      run(nextPlan: jsonEncode(plan.data));
    } on FormatException {
      setState(() => message = '请核对药名与每日时间，使用 HH:mm，避免重复时点');
    }
  }

  bool watching = false;
  DateTime? pending;
  int? undo, stock;
  bool get live =>
      mounted &&
      !closed &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value;
  @override
  void initState() {
    super.initState();
    if (MedicationAlert.current?.target != widget.target) {
      MedicationAlert.current?.stop();
    }
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    IdentityRepository.receiptScope.addListener(close);
    run();
  }

  void close() {
    if (!mounted || closed) return;
    setState(() => closed = true);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) close();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(close);
    IdentityRepository.receiptScope.removeListener(close);
    refresh?.cancel();
    planName.dispose();
    clocks.dispose();
    name.dispose();
    time.dispose();
    super.dispose();
  }

  void clear() {
    pending = null;
    undo = null;
    name.clear();
    time.clear();
  }

  Future<void> run({
    bool commit = false,
    bool review = false,
    int? revoke,
    int? share,
    bool sync = false,
    String? nextPlan,
    bool poll = false,
  }) async {
    if (!live || busy) return;
    refresh?.cancel();
    watching = sync || share != null || (review && widget.target != 'self');
    final previous = shared;
    shared = [];
    generation++;
    setState(() {
      busy = true;
      if (!poll) message = '';
    });
    try {
      final indexWasNew = undo == null;
      final raw = time.text.trim(), drug = name.text.trim();
      final at = DateTime.tryParse(raw);
      if (review &&
          (drug.isEmpty ||
              at == null ||
              at.isAfter(DateTime.now()) ||
              at.toString().split('.').first != raw)) {
        message = '请填写药名并核对实际日期和时间，不能晚于现在';
        return;
      }
      if (commit && pending != null && widget.target != 'self') {
        String snapshot(List<MedicationFact> facts) => jsonEncode([
          for (final f in facts)
            if (f.withdrawn.isEmpty &&
                nearbyMedication(pending!, DateTime.parse(f.occurred)))
              f.toJson(),
        ]);
        await widget.repo.medication(
          widget.target,
          widget.label,
          revision,
          () => live,
          receive: (items) {
            if (live) shared = items;
          },
        );
        if (!live) return;
        if (snapshot(previous) != snapshot(shared)) {
          watching = true;
          message = '相近记录有变化，请重新核对';
          return;
        }
        shared = [];
      }
      final result = await widget.repo.medication(
        widget.target,
        widget.label,
        revision,
        () => live,
        expected: commit || share != null || nextPlan != null ? rows : null,
        readPlan: (value) {
          snapshotPlan = value;
          plan = MedicationPlan(jsonDecode(value));
        },
        expectedPlan: snapshotPlan,
        nextPlan: nextPlan,
        share: share,
        receive: watching
            ? (items) {
                if (live) shared = items;
              }
            : null,
        name: commit ? drug : null,
        at: pending,
        undo: undo,
      );
      if (!live) return;
      ready = true;
      if (revoke != null &&
          (revoke >= result.length ||
              result[revoke]['confirmed'] != rows[revoke]['confirmed'] ||
              result[revoke]['undone'] != null)) {
        throw StateError('changed');
      }
      rows = result;
      if (nextPlan != null) {
        planName.clear();
        clocks.clear();
        message = '已更新本机提醒';
      }
      if (watching && !review) {
        if (share != null) message = '已同步本条，请核对相近记录';
      }
      if (review) {
        name.text = drug;
        time.text = raw;
        pending = at;
      } else if (!watching) {
        clear();
        undo = revoke;
        if (commit) message = indexWasNew ? '已在本机记录' : '已撤销误记';
      }
    } catch (error) {
      if (!live) return;
      MedicationAlert.current?.handleFailure(error);
      pending = null;
      undo = null;
      planName.clear();
      clocks.clear();
      plan = MedicationPlan({});
      snapshotPlan = "{}";
      rows = [];
      shared = [];
      watching = false;
      ready = false;
      final draft =
          error is ApiFailure &&
          error.code == 'network' &&
          name.text.isNotEmpty;
      if (!draft) clear();
      message = draft
          ? '断网，输入仅暂留本页。刷新核权后请重新核对，离开即丢弃。'
          : '未能核实权限或本机记录，请联网刷新后核对历史。${MedicationAlert.current == null ? "前台通知未开启，请核权后重新开启。" : "本分钟不提示，后续时点重新核权。"}';
    } finally {
      if (live) {
        setState(() => busy = false);
        if (planning && ready) {
          refresh = Timer(const Duration(seconds: 5), () {
            if (live && !busy) run(poll: true);
          });
        } else if (watching && ready) {
          refresh = Timer(const Duration(seconds: 5), () {
            if (live && !busy) run(sync: true);
          });
        }
      }
    }
  }

  String stamp(String value) =>
      DateTime.parse(value).toLocal().toString().split('.').first;
  String entry(Map<String, dynamic> r) =>
      "${r['name']} · ${stamp(r['at'])} · ${r['author']}";
  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    final rendered = DateTime.now();
    final epoch = generation;
    Widget button(String text, VoidCallback action) => OutlinedButton(
      onPressed: busy
          ? null
          : () {
              if (live && !busy && epoch == generation) {
                if (planning &&
                    medicationDay(rendered) != medicationDay(DateTime.now())) {
                  selectedDay = null;
                  run();
                  return;
                }
                action();
              }
            },
      child: Text(text),
    );
    final today = DateTime.now();
    final day = selectedDay ?? today;
    final at = pending, index = undo;
    final combined =
        [
          for (final r in rows)
            if (r['undone'] == null &&
                r['withdrawing'] != true &&
                !shared.any((f) => f.mine && f.id == r['syncId']))
              r,
          for (final f in shared)
            if (f.withdrawn.isEmpty &&
                !(f.mine &&
                    rows.any(
                      (row) =>
                          row['syncId'] == f.id && row['withdrawing'] == true,
                    )))
              <String, dynamic>{
                'at': f.occurred,
                'name': f.name,
                'author': f.author,
                'confirmed': f.confirmed,
              },
        ]..sort(
          (a, b) => DateTime.parse(b['at']).compareTo(DateTime.parse(a['at'])),
        );
    final matches = combined
        .where(
          (r) =>
              at != null &&
              r['undone'] == null &&
              nearbyMedication(at, DateTime.parse(r['at'])),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text('确认用药'),
        actions: [button('返回', close)],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.label),
            const Text('默认仅本机 · 提醒、待办和出库不代表实际用药'),
            if (message.isNotEmpty) Text(message),
            if (busy && !planning)
              const Text('核对中…')
            else if (!ready)
              button(
                '刷新核权',
                () => run(sync: !planning && widget.target != 'self'),
              )
            else if (planning) ...[
              const Text(
                '用药提醒与复核 · 可为当前对象开启通用通知。离开此页后仅本机应用前台、联网且到点当分钟核权通过时尝试，不补发。换人、切家、重启或失权后请重新开启。未授权也可手记。',
              ),
              const Text('只照家人已核对的安排填写。购买、出库、到点或跳过都不会生成实记。'),
              if (MedicationAlert.current?.target == widget.target)
                button('关闭前台通知', () {
                  MedicationAlert.current?.stop();
                  setState(() {});
                })
              else
                button('开启前台通知', () async {
                  refresh?.cancel();
                  setState(() => busy = true);
                  bool allowed = false;
                  try {
                    allowed =
                        await MedicationAlert.channel.invokeMethod<bool>(
                          'request',
                        ) ==
                        true;
                  } catch (_) {}
                  if (!live) return;
                  if (allowed) {
                    MedicationAlert(
                      widget.repo,
                      widget.target,
                      widget.label,
                    ).start();
                  }
                  setState(() {
                    busy = false;
                    message = allowed ? '已开启前台通用通知' : '通知未授权，仍可手记';
                  });
                  run(poll: true);
                }),
              button('返回手记', () {
                planning = false;
                selectedDay = null;
                planName.clear();
                clocks.clear();
                run();
              }),
              TextField(
                controller: planName,
                enableSuggestions: false,
                autocorrect: false,
                maxLength: 80,
                decoration: const InputDecoration(labelText: '安排中的药名'),
              ),
              TextField(
                controller: clocks,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: '每日本地时间 · HH:mm，多点用空格分隔',
                ),
              ),
              button(
                '已核对安排，从今天开始',
                () => changePlan(
                  () => plan.add(planName.text, clocks.text, DateTime.now()),
                ),
              ),
              Text('核对日期 · ${medicationDay(day)}'),
              Wrap(
                children: [
                  button(
                    '前一天',
                    () => setState(
                      () => selectedDay = DateTime(
                        day.year,
                        day.month,
                        day.day - 1,
                      ),
                    ),
                  ),
                  button('今天', () => setState(() => selectedDay = null)),
                  if (medicationDay(day).compareTo(medicationDay(today)) < 0)
                    button(
                      '后一天',
                      () => setState(
                        () => selectedDay = DateTime(
                          day.year,
                          day.month,
                          day.day + 1,
                        ),
                      ),
                    ),
                ],
              ),
              if (plan.slots(day).isEmpty) const Text('当天没有安排'),
              for (final slot in plan.slots(day)) ...[
                const Divider(),
                Text('${slot.time} · ${slot.name} · ${slot.status(rows)}'),
                for (final line in slot.log.entries)
                  Text('提醒${line.key} · ${stamp(line.value)}'),
                if (slot.evidence(rows) case final row?)
                  Text('依据 · ${entry(row)}'),
                if (slot.status(rows) == '待确认') ...[
                  if (!slot.due.isAfter(today))
                    const Text('时间已到，请核对实际记录', semanticsLabel: '有安排待核对'),
                  button('跳过这一次', () => changePlan(slot.skip)),
                  const Text('已发生请先手记，再核对本人或代管对象、药名和实际时间。仅关联本机实记。'),
                  for (final row in rows)
                    if (slot.accepts(row) && !plan.linked(row))
                      button(
                        '确认关联 · ${widget.label} · ${entry(row)}',
                        () => changePlan(() => plan.link(slot, row)),
                      ),
                ] else if (slot.days[slot.day] != null)
                  button('撤回本次标记', () => changePlan(slot.reset)),
                if (selectedDay == null && slot.rule['end'] == null)
                  button(
                    '取消每日 ${slot.time} 提醒',
                    () => changePlan(() => slot.cancel(DateTime.now())),
                  ),
              ],
            ] else if (stock != null)
              MedicineLinkPanel(
                repo: widget.repo,
                target: widget.target,
                label: widget.label,
                rows: rows,
                index: stock!,
                description: entry(rows[stock!]),
                revision: revision,
                live: () => live,
                onClose: () {
                  setState(() {
                    stock = null;
                  });
                  run();
                },
              )
            else if (at != null || index != null) ...[
              if (at != null) ...[
                Text('核对已发生的用药 · ${name.text.trim()} · ${time.text.trim()}'),
                if (matches.isNotEmpty) ...[
                  const Text('前后 30 分钟内已有记录，请逐笔核对。仅用于查重，不判断能否用药。'),
                  for (final row in matches) Text(entry(row)),
                ],
              ] else
                Text('撤销这笔误记？原记录和撤销时间将保留。\n${entry(rows[index!])}'),
              button(
                '取消',
                () => setState(() {
                  generation++;
                  clear();
                }),
              ),
              button(
                index != null
                    ? '确认撤销'
                    : matches.isEmpty
                    ? '确认已用药'
                    : '已核对，另记一次',
                () => run(commit: true),
              ),
            ] else ...[
              TextField(
                controller: name,
                enableSuggestions: false,
                autocorrect: false,
                maxLength: 80,
                decoration: const InputDecoration(labelText: '药名'),
              ),
              TextField(
                controller: time,
                decoration: const InputDecoration(
                  labelText: '实际本地时间',
                  hintText: 'YYYY-MM-DD HH:mm:ss',
                ),
              ),
              button('核对用药', () => run(review: true)),
              button('用药提醒与复核', () {
                planning = true;
                run();
              }),
              button('取消', close),
              if (widget.target != 'self') ...[
                const Text(
                  '默认仅本机。逐条同步药名、实际时间、确认时间和署名，仅本家该孩子的有效代管人可见。撤销同步保留痕迹。',
                ),
                button('核对本家同步记录', () => run(sync: true)),
                if (watching) ...[
                  const Text('本机与本家实记 · 前后 30 分钟内请逐笔复核，不自动合并'),
                  for (final r in combined)
                    Text(
                      '${entry(r)} · 确认 ${stamp(r["confirmed"])}${combined.any((other) => !identical(other, r) && nearbyMedication(DateTime.parse(other["at"]), DateTime.parse(r["at"]))) ? " · 相近待复核" : ""}',
                    ),
                  for (final f in shared.where((f) => f.withdrawn.isNotEmpty))
                    Text(
                      '已撤销 · ${f.name} · ${f.author} · ${stamp(f.withdrawn)}',
                    ),
                ],
              ],
              Text('本机历史 · ${rows.length} 条（含撤销）'),
              for (var i = rows.length - 1; i >= 0; i--) ...[
                Text(entry(rows[i])),
                if (rows[i]['withdrawing'] != true &&
                    (rows[i]['undone'] == null || rows[i]['stockId'] != null))
                  button('核对库存关联', () {
                    refresh?.cancel();
                    setState(() {
                      stock = i;
                      watching = false;
                      shared = [];
                      clear();
                      message = '';
                    });
                  }),
                if (rows[i]['withdrawing'] == true)
                  const Text('撤销待核对 · 请重试撤销，暂不计为有效记录'),
                if (widget.target != 'self' &&
                    rows[i]['undone'] == null &&
                    rows[i]['withdrawing'] != true)
                  button(
                    rows[i]['syncId'] == null ? '同步这一条' : '核对并重试同步这一条',
                    () => run(share: i),
                  ),
                if (rows[i]['undone'] != null)
                  Text("已撤销 · ${stamp(rows[i]['undone'])}")
                else
                  button('撤销误记', () => run(revoke: i)),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
