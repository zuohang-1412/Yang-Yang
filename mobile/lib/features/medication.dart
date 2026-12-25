import 'dart:async';
import 'dart:convert';

import '../api/client.g.dart';
import '../api/transport.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'medicine_link.dart';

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
  }) async {
    if (!live || busy) return;
    refresh?.cancel();
    watching = sync || share != null || (review && widget.target != 'self');
    final previous = shared;
    shared = [];
    generation++;
    setState(() {
      busy = true;
      message = '';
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
        expected: commit || share != null ? rows : null,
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
      pending = null;
      undo = null;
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
          : '未能核实权限或本机记录，请联网刷新后核对历史';
    } finally {
      if (live) {
        setState(() => busy = false);
        if (watching && ready) {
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
    final epoch = generation;
    Widget button(String text, VoidCallback action) => OutlinedButton(
      onPressed: busy
          ? null
          : () {
              if (live && !busy && epoch == generation) action();
            },
      child: Text(text),
    );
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
            if (busy)
              const Text('核对中…')
            else if (!ready)
              button('刷新核权', () => run(sync: widget.target != 'self'))
            else if (stock != null)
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
