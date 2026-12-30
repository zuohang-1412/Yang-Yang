part of 'ledger_panel.dart';

class _ReportPanel extends StatefulWidget {
  const _ReportPanel(this.parent, this.data, {super.key});
  final _LedgerPanelState parent;
  final Ledger data;
  @override
  State<_ReportPanel> createState() => _ReportState();
}

class _ReportState extends State<_ReportPanel> {
  late final parent = widget.parent,
      l = widget.data,
      b = parent.book,
      a = parent.account;
  final changes = <String, int>{};
  final now = DateTime.now();
  late String from = '${dayNumber(DateTime(now.year, now.month))}',
      until = '${dayNumber(now)}';
  String reason = '', notice = '';
  CashReport? report;
  ({Posting order, Map<int, int> delta})? plan;
  String? output;
  bool writing = false;
  void clear() {
    plan = null;
    notice = '';

    output = null;
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }

  Future<void> export(CashReport r) async {
    if (writing) return;
    setState(() {
      clear();
      writing = true;
    });
    File? file;
    try {
      final dir = await getTemporaryDirectory();
      final current = await parent.widget.repo.ledger(parent.widget.owner);
      if (!mounted || report != r) return;
      if (current.snapshot != l.snapshot) throw StateError('请刷新');
      file = File('${dir.path}/report-${const Uuid().v4()}.csv');
      await file.writeAsString(r.csv, flush: true);
      if (base64Encode(await file.readAsBytes()) !=
          base64Encode(utf8.encode(r.csv))) {
        throw StateError('回读失败');
      }
      final latest = await parent.widget.repo.ledger(parent.widget.owner);
      if (!mounted || report != r) return;
      if (latest.snapshot != l.snapshot) throw StateError('快照变化');
      output = r.csv;
      setState(() => notice = '已回读预览，尚未保存');
    } catch (_) {
      if (mounted && report == r) setState(() => notice = '请刷新账户后重新导出');
    } finally {
      try {
        if (file != null && await file.exists()) await file.delete();
      } on FileSystemException {
        if (mounted) notice = '请检查临时文件清理';
      }
      if (mounted) setState(() => writing = false);
    }
  }

  Widget audit(Posting h) {
    final entries = jsonDecode(h.fields.last) as Map;
    return Column(
      children: [
        Text('${h.fields[0]} · ${h.fields[1]}'),
        for (final e in entries.entries)
          Text(
            '${e.value[2]} · ${e.key} · ¥${money(e.value[0])} → ¥${money(e.value[1])}',
          ),
      ],
    );
  }

  Widget input(String name, String initial, void Function(String) change) =>
      TextFormField(
        key: ValueKey(name),
        initialValue: initial,
        decoration: InputDecoration(labelText: name),
        onChanged: (s) => setState(() {
          clear();
          change(s.trim());
        }),
      );
  Widget group(String label, Iterable<Posting> items) => ExpansionTile(
    title: Text(label),
    children: [
      if (items.isEmpty) const Text('当日无流水'),
      for (final x in items)
        Text(
          '${x.date} ${x.kind} ¥${money(x.cents)} · ${x.fields.join(" ")} · ${x.id}',
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final r = report, p = plan;
    final rows = r?.rows ?? <Posting>[];
    final spent = total(rows, '支出'), inc = total(rows, '收入');
    final expenses = rows.where((x) => x.kind == '支出');
    void reset(String s) {
      report = null;
      changes.clear();
    }

    return ExpansionTile(
      title: const Text('消费报表与纠错'),
      children: [
        Text('$b · $a · 按自然日统计，转账不计收支。独立于外层筛选。'),
        input('起日 YYYYMMDD', from, (s) {
          from = s;
          reset(s);
        }),
        input('止日 YYYYMMDD', until, (s) {
          until = s;
          reset(s);
        }),
        TextButton(
          onPressed: () => setState(() {
            clear();
            try {
              if (!RegExp(r'^\d{8}$').hasMatch(from) ||
                  !RegExp(r'^\d{8}$').hasMatch(until)) {
                throw StateError('请填写八位日期');
              }
              report = l.report(
                b,
                a,
                int.tryParse(from) ?? 0,
                int.tryParse(until) ?? 0,
              );
            } on StateError catch (e) {
              notice = e.message;
            }
          }),
          child: const Text('查看报表'),
        ),
        if (r != null) ...[
          group(
            '收支结余 ¥${money(inc - spent)}',
            rows.where((x) => x.kind != '转账'),
          ),
          for (final m in rows.map((x) => x.date ~/ 100).toSet())
            Builder(
              builder: (_) {
                final month = rows.where(
                  (x) => x.date ~/ 100 == m && x.kind != '转账',
                );
                return group(
                  '$m 收入 ¥${money(total(month, "收入"))} · 支出 ¥${money(total(month, "支出"))}',
                  month,
                );
              },
            ),
          for (final c in expenses.map(category).toSet())
            Builder(
              builder: (_) {
                final list = expenses.where((x) => category(x) == c);
                return group(
                  '$c · ${(100 * total(list, "支出") / spent).toStringAsFixed(1)}%',
                  list,
                );
              },
            ),
          ExpansionTile(
            title: Text('已结束的零开销日 ${r.zero.length} 天'),
            children: [
              for (final day in r.zero)
                group('$day', rows.where((x) => x.date == day)),
            ],
          ),
          TextButton(
            onPressed: () => export(r),
            child: const Text('导出本账户区间 CSV'),
          ),
          if (output != null) ...[
            SelectableText(output!),
            TextButton(
              onPressed: () => parent.widget.saveReport(
                l.snapshot,
                output!,
                () => mounted && report == r && output != null,
              ),
              child: const Text('选择文件夹保存 CSV'),
            ),
          ],
          const Text('批量更正金额（元），填 0 删除，留空跳过。转账、垫付和计划关联只读。'),
          for (final x in rows)
            if (l.editable(x))
              input('${x.date} ${x.kind} ¥${money(x.cents)} · ${x.id}', '', (
                s,
              ) {
                if (s.isEmpty) {
                  changes.remove(x.id);
                } else {
                  changes[x.id] = expenseCents(s) ?? -1;
                }
              })
            else
              Text('${x.date} ${x.kind} · 只读'),
          for (final x in l.removed.values.where(
            (x) =>
                x.book == b &&
                x.account == a &&
                x.date >= int.parse(from) &&
                x.date <= int.parse(until),
          ))
            CheckboxListTile(
              title: Text(
                '恢复 ${x.date} ${x.kind} ¥${money(x.cents)} · ${x.id}',
              ),
              value: changes.containsKey(x.id),
              onChanged: (v) => setState(() {
                clear();
                if (v == true) {
                  changes[x.id] = x.cents;
                } else {
                  changes.remove(x.id);
                }
              }),
            ),
          input('纠错原因', reason, (s) => reason = s),
          TextButton(
            onPressed: () => setState(() {
              clear();
              try {
                plan = l.preview(
                  const Uuid().v4(),
                  b,
                  a,
                  parent.widget.owner,
                  reason,
                  changes,
                );
              } on StateError catch (e) {
                notice = e.message;
              }
            }),
            child: const Text('预览差额'),
          ),
          if (p != null) ...[
            audit(p.order),
            for (final e in p.delta.entries)
              Text('${e.key} 结余变化 ¥${money(e.value)}'),
            Text('总差额 ¥${money(p.delta.values.fold<int>(0, (s, n) => s + n))}'),
            TextButton(
              onPressed: () => setState(clear),
              child: const Text('取消预览'),
            ),
            TextButton(
              onPressed: parent.busy || parent.pending != null
                  ? null
                  : () => parent.load(p.order),
              child: const Text('确认纠错'),
            ),
          ],
        ],
        if (notice.isNotEmpty) Text(notice),
        ExpansionTile(
          title: const Text('调整记录'),
          children: [for (final h in l.history(b, a)) audit(h)],
        ),
      ],
    );
  }
}
