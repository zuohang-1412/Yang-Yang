import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'expenses.dart' show money;
import 'ledger.dart';

class LoanPanel extends StatefulWidget {
  const LoanPanel({
    super.key,
    required this.ledger,
    required this.book,
    required this.family,
    required this.save,
    required this.locked,
  });
  final Ledger ledger;
  final String book;
  final bool family, locked;
  final Future<void> Function(Posting) save;
  @override
  State<LoanPanel> createState() => _LoanPanelState();
}

class _LoanPanelState extends State<LoanPanel> {
  String kind = '垫付', source = '', notice = '';
  bool personal = false;
  final values = <String, String>{};
  int revision = 0;
  Widget input(String name) => TextField(
    key: ValueKey((name, revision)),
    enabled: !widget.locked,
    maxLength: 48,
    decoration: InputDecoration(labelText: name, counterText: ''),
    onChanged: (v) => values[name] = v.trim(),
  );
  void reset() {
    values.clear();
    revision++;
    source = '';
    notice = '';
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.ledger;
    final priv = !widget.family && personal;
    final items = l.advances.values.where(
      (a) => a.entry.book == widget.book && a.entry.private == priv,
    );
    final totals = <(String, Parties), int>{};
    final linked = <String>{};
    for (final a in items) {
      linked.add(a.entry.to);
      for (final e in a.due.entries) {
        final k = (a.code, e.key);
        totals[k] = (totals[k] ?? 0) + e.value;
      }
    }
    final sources = l
        .find(widget.book, '', null, 1, [])
        .where(
          (p) =>
              p.kind == '支出' &&
              p.private == priv &&
              !l.gifts.containsKey(p.id) &&
              !linked.contains(p.id),
        )
        .toList();
    final opening = kind == '垫付';
    final labels = [
      '业务单号',
      '币种（默认 CNY）',
      if (opening) '每单位折人民币（默认 1）',
      '原币总额',
      if (opening) ...[
        '付款人及金额',
        '用途及金额',
        '承担人及金额',
      ] else ...[
        '欠款人',
        '垫款人',
        '垫付单号及分配金额',
      ],
    ];
    Future<void> submit() async {
      final row = sources.where((s) => s.id == source).firstOrNull;
      if (opening && row == null) {
        setState(() => notice = '请先选择原支出');
        return;
      }
      final fields = [for (final name in labels) values[name] ?? ''];
      fields[1] = fields[1].isEmpty ? 'CNY' : fields[1].toUpperCase();
      if (opening && fields[2].isEmpty) fields[2] = '1';
      final event = Posting(
        const Uuid().v4(),
        widget.book,
        opening ? row!.account : '',
        kind,
        0,
        dayNumber(DateTime.now()),
        fields,
        opening ? source : '',
        private: priv,
      );
      try {
        Ledger(l.encode()).post(event);
      } on StateError catch (e) {
        setState(() => notice = e.message);
        return;
      }
      await widget.save(event);
      if (mounted && widget.ledger != l) setState(reset);
    }

    return ExpansionTile(
      title: const Text('借还与报销'),
      children: [
        const Text('仅核对本机已有支出，不收付款。共同消费请在原分摊结清。'),
        if (!widget.family)
          SwitchListTile(
            title: const Text('核对私人账户'),
            value: personal,
            onChanged: widget.locked
                ? null
                : (v) => setState(() {
                    personal = v;
                    reset();
                  }),
          ),
        for (final e in totals.entries)
          Text(
            '合计 · ${e.key.$2.$1} 欠 ${e.key.$2.$2} · ${e.key.$1} ${loanMoney(e.key.$1, e.value)}',
          ),
        for (final a in items) ...[
          Text(
            '${a.entry.fields.first} · ${a.entry.account} · ${a.code} ${a.entry.fields[3]} · 汇率 ${a.entry.fields[2]}\n付款 ${a.entry.fields[4]}\n用途 ${a.entry.fields[5]}\n承担 ${a.entry.fields[6]}',
          ),
          for (final e in a.due.entries)
            Text(
              '${e.key.$1} 欠 ${e.key.$2} · ${a.code} ${loanMoney(a.code, e.value)}',
            ),
          for (final h in a.history)
            Text(
              '${h.date} ${h.kind} ${h.fields.first} · ${h.fields[3]} → ${h.fields[4]} · 整单分配 ${h.fields.last}',
            ),
          const Divider(),
        ],
        Wrap(
          children: [
            for (final k in loanKinds)
              ChoiceChip(
                label: Text(k),
                selected: k == kind,
                onSelected: widget.locked
                    ? null
                    : (_) => setState(() {
                        kind = k;
                        reset();
                      }),
              ),
          ],
        ),
        if (opening) ...[
          const Text('选择尚未关联的原支出。付款、用途、承担各自合计须等于原币总额，按填写顺序匹配净欠款。'),
          for (final p in sources)
            ChoiceChip(
              label: Text(
                '${p.date} ${p.account} ¥${money(p.cents)} · ${p.fields.where((v) => v.isNotEmpty).join(" ")}',
              ),
              selected: source == p.id,
              onSelected: widget.locked
                  ? null
                  : (_) => setState(() => source = p.id),
            ),
        ] else
          const Text('同一币种、借还双方及范围可一起核对。调增最多恢复到原欠款。'),
        Text(
          opening
              ? '分列填写，如 甲:70,乙:50。汇率最多八位小数。'
              : '按垫付单分配，如 A:10,B:20。合计须等于原币总额。',
        ),
        for (final label in labels) input(label),
        if (notice.isNotEmpty) Text(notice),
        TextButton(
          onPressed: widget.locked ? null : submit,
          child: Text('确认$kind'),
        ),
      ],
    );
  }
}
