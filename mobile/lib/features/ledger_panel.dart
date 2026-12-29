import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'expenses.dart' show expenseCents, money;
import 'identity/data/identity_repository.dart';
import 'ledger.dart';

class LedgerPanel extends StatefulWidget {
  const LedgerPanel(this.repo, this.owner, this.masked, {super.key});
  final IdentityRepository repo;
  final String owner;
  final bool masked;
  @override
  State<LedgerPanel> createState() => _LedgerPanelState();
}

class _LedgerPanelState extends State<LedgerPanel> {
  Ledger? data;
  String book = '', account = '', kind = '支出', message = '';
  bool family = true, private = true, busy = false;
  Posting? pending;
  final inputs = <String, TextEditingController>{};
  static const dimensions = ['人', '项目', '商户', '标签'];
  TextEditingController control(String label) =>
      inputs.putIfAbsent(label, () => TextEditingController());
  String value(String label) => control(label).text.trim();
  @override
  void dispose() {
    for (final c in inputs.values) {
      c.dispose();
    }
    super.dispose();
  }

  Widget field(String label) => TextField(
    controller: control(label),
    enabled: !busy && pending == null,
    maxLength: 48,
    decoration: InputDecoration(labelText: label, counterText: ''),
    onChanged: (_) => setState(() {}),
  );
  Future<void> load([Posting? entry]) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final next = await widget.repo.ledger(widget.owner, entry);
      if (!mounted) return;
      data = next;
      if (entry is PlanOrder) {
        pending = null;
        message = '计划已更新';
        for (final label in ['计划或实收付金额（元）', '首期或实收付日 YYYYMMDD', '期数 1–120']) {
          control(label).clear();
        }
      } else if (entry != null) {
        book = entry.book;
        family = !entry.private;
        account = '';
        pending = null;
        for (final c in inputs.values) {
          c.clear();
        }
        message = '已记入本机';
      } else if (next.books.isNotEmpty && book.isEmpty) {
        book = next.visibleBooks(family).firstOrNull ?? '';
      }
    } on StateError catch (e) {
      message = e.message;
      pending = null;
    } catch (_) {
      pending = entry;
      message = '读写未确认，请按原单重试';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  void save() {
    if (pending != null) {
      load(pending);
      return;
    }
    final amount = expenseCents(value('金额（元）'));
    final date = value('日期 YYYYMMDD');
    if (amount == null ||
        amount == 0 ||
        date.isNotEmpty && !RegExp(r'^\d{8}$').hasMatch(date)) {
      setState(() => message = '请核对金额和日期');
      return;
    }
    load(
      Posting(
        const Uuid().v4(),
        value('账本'),
        value('账户'),
        kind,
        amount,
        int.tryParse(date) ?? dayNumber(DateTime.now()),
        [for (final d in dimensions) value(d)],
        kind == '转账' ? value('转入账户') : '',
        private: private,
      ),
    );
  }

  Widget periods(Ledger l, String a) {
    if (widget.masked) return const Text('周期收支与分期 · 金额已遮挡');
    final end =
        int.tryParse(value('预计截止日 YYYYMMDD')) ??
        (value('预计截止日 YYYYMMDD').isEmpty ? dayNumber(DateTime.now()) : 0);
    final valid =
        end >= 19000101 && end <= 99991231 && dayNumber(ledgerDate(end)) == end;
    final month = end ~/ 100;
    final key = (book, a, month);
    final (spent, reserved) = l.budget(book, a, month);
    final limit = l.limits[key];
    final blocked = busy || pending != null;
    Widget action(String name, String op, [Due? due, Posting? link]) =>
        TextButton(
          onPressed: blocked
              ? null
              : () {
                  final date = value('首期或实收付日 YYYYMMDD');
                  load(
                    l.order(
                      const Uuid().v4(),
                      op,
                      book,
                      a,
                      op == '月预算' || op == '知道了'
                          ? end
                          : date.isEmpty
                          ? dayNumber(DateTime.now())
                          : int.tryParse(date) ?? 0,
                      expenseCents(value('计划或实收付金额（元）')) ?? 0,
                      int.tryParse(value('期数 1–120')) ?? 0,
                      due?.id ?? '',
                      link?.id ?? '',
                    ),
                  );
                },
          child: Text(name),
        );
    return ExpansionTile(
      key: ValueKey((book, a, family)),
      title: const Text('周期收支与分期'),
      subtitle: Text('$book · $a'),
      children: [
        field('预计截止日 YYYYMMDD'),
        if (valid) ...[
          Text('预计余额（截至 $end） ¥${amount(l.forecast(book, a, end))}'),
          Text('$month 自然月 · 已花 ¥${amount(spent)} · 计划预留 ¥${amount(reserved)}'),
          Text(
            '可安排 ${limit == null ? "待设预算" : "¥${amount(limit - spent - reserved)}"}',
          ),
          if (l.alerts.contains(key)) ...[
            const Text('已花与预留曾达到月预算'),
            action('知道了', '知道了'),
          ],
        ] else
          const Text('请核对截止日'),
        const Text(
          '日期留空为今天。预计余额含截止日内流水与待核对计划。每月一期，分期填总额，尾差放最后一期。修改填每期金额，未来仅改后续未确认期。',
        ),
        field('计划或实收付金额（元）'),
        field('首期或实收付日 YYYYMMDD'),
        field('期数 1–120'),
        Wrap(
          children: [
            for (final op in ['周期收入', '周期支出', '分期']) action(op, op),
            if (valid) action('设截止月预算', '月预算'),
          ],
        ),
        if (message.isNotEmpty) Text(message),
        if (pending is PlanOrder)
          TextButton(
            onPressed: busy ? null : () => load(pending),
            child: const Text('重试计划原单'),
          ),
        TextButton(
          onPressed: blocked ? null : () => load(),
          child: const Text('刷新计划'),
        ),
        for (final d in l.dues.values.where((d) => d.matches(book, a)))
          ExpansionTile(
            key: ValueKey(d.id),
            title: Text(
              '${d.date} · ${d.series.kind} 第${d.index + 1}期 ¥${amount(d.cents)}',
            ),
            subtitle: Text(
              d.cancelled
                  ? '已取消'
                  : d.open
                  ? '待核对 · 未入账'
                  : '已核对 ${l.receipt(d)!.date} ¥${amount(l.receipt(d)!.cents)}',
            ),
            children: d.open
                ? [
                    Wrap(
                      children: [
                        action('仅改本次', '本次', d),
                        if (d.index + 1 < d.series.count)
                          action('修改未来', '以后', d),
                        action('取消本次', '取消本次', d),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('取消计划'),
                      children: [action('确认取消全部未确认期', '取消计划', d)],
                    ),
                    const Text('请先核对已有流水（含跨月），关联后只释放本期预留。未登记时在上方填实际金额与日期。'),
                    for (final p in l.candidates(d))
                      action(
                        '关联 ${p.date} ${p.kind} ¥${amount(p.cents)} ${p.fields.join(" ")} · ${p.id}',
                        '关联',
                        d,
                        p,
                      ),
                    action('已核对，补记实际${d.kind}', '实付', d),
                  ]
                : const [],
          ),
      ],
    );
  }

  String amount(int cents) => widget.masked ? '••••' : money(cents);
  @override
  Widget build(BuildContext context) {
    final l = data;
    final start =
        int.tryParse(value('起始日 1–31')) ?? (value('起始日 1–31').isEmpty ? 1 : 0);
    final month = int.tryParse(value('账月 YYYYMM'));
    final valid =
        start >= 1 &&
        start <= 31 &&
        (value('账月 YYYYMM').isEmpty ||
            month != null &&
                month >= 190001 &&
                month <= 999912 &&
                month % 100 >= 1 &&
                month % 100 <= 12);
    final rows =
        l?.find(book, account, month, start, [
          for (final d in dimensions) value('筛选$d'),
        ], family: family).toList() ??
        [];
    final accounts = l?.accounts(book, family: family) ?? <String>{};
    return ExpansionTile(
      title: const Text('多账本与账户'),
      onExpansionChanged: (open) {
        if (open && data == null) load();
      },
      children: [
        const Text('仅本人本机，不同步。家庭合计只统计所选本机账本的家庭账户。共同消费在下方单列，请勿重复补记。'),
        if (message.isNotEmpty) Text(message),
        if (l == null && !busy)
          TextButton(onPressed: () => load(), child: const Text('重新读取')),
        if (l != null) ...[
          Wrap(
            children: [
              for (final b in l.visibleBooks(family))
                ChoiceChip(
                  label: Text(b),
                  selected: b == book,
                  onSelected: (_) => setState(() {
                    book = b;
                    account = '';
                  }),
                ),
            ],
          ),
          SwitchListTile(
            title: const Text('家庭合计'),
            subtitle: Text(family ? '已排除私人账户' : '本人全部账户，含私人'),
            value: family,
            onChanged: busy || pending != null
                ? null
                : (v) => setState(() {
                    family = v;
                    if (!l.visibleBooks(v).contains(book)) {
                      book = l.visibleBooks(v).firstOrNull ?? '';
                    }
                    for (final c in inputs.values) {
                      c.clear();
                    }
                    message = '';
                    private = true;
                    kind = '支出';
                    account = '';
                  }),
          ),
          Text(
            '账户总余额（全部日期） ¥${amount(accounts.fold<int>(0, (s, a) => s + l.balance(book, a)))}',
          ),
          Wrap(
            children: [
              for (final a in accounts)
                FilterChip(
                  label: Text(
                    '${l.hidden(book, a)! ? "私人" : "家庭"} · $a ¥${amount(l.balance(book, a))}',
                  ),
                  selected: a == account,
                  onSelected: (v) => setState(() => account = v ? a : ''),
                ),
            ],
          ),
          if (accounts.contains(account))
            periods(l, account)
          else if (accounts.isNotEmpty)
            const Text('选择一个账户查看周期收支与分期'),
          ExpansionTile(
            key: const ValueKey('组合筛选'),
            title: const Text('组合筛选'),
            children: [
              for (final d in dimensions) field('筛选$d'),
              field('账月 YYYYMM'),
              field('起始日 1–31'),
              const Text('账月按起始月命名，短月取最后一天。留空查全部，默认每月 1 日。'),
              TextButton(
                onPressed: () => setState(() {
                  account = '';
                  for (final e in inputs.entries) {
                    if (e.key.startsWith('筛选') ||
                        e.key.startsWith('账月') ||
                        e.key.startsWith('起始日')) {
                      e.value.clear();
                    }
                  }
                }),
                child: const Text('清除筛选'),
              ),
            ],
          ),
          if (!valid)
            const Text('请核对账月和起始日')
          else ...[
            Text(
              '收入 ¥${amount(total(rows, "收入"))} · 支出 ¥${amount(total(rows, "支出"))}',
            ),
            for (final r in rows.reversed)
              Text(
                '${r.date} · ${r.account}${r.to.isEmpty ? "" : " → ${r.to}"} · ${r.kind} ¥${amount(r.cents)}\n${r.fields.where((s) => s.isNotEmpty).join(" · ")}',
              ),
          ],
          ExpansionTile(
            key: const ValueKey('新增本机流水'),
            title: const Text('新增本机流水'),
            children: [
              const Text('首次收支创建账本和账户，同一本内按账户名识别。范围固定，只能在同范围已有账户间转账。日期留空为今天。'),
              field('账本'),
              field('账户'),
              SwitchListTile(
                title: const Text('私人账户'),
                value: private,
                onChanged: busy || pending != null
                    ? null
                    : (v) => setState(() => private = v),
              ),
              Wrap(
                children: [
                  for (final k in ['收入', '支出', '转账'])
                    ChoiceChip(
                      label: Text(k),
                      selected: k == kind,
                      onSelected: busy || pending != null
                          ? null
                          : (_) => setState(() => kind = k),
                    ),
                ],
              ),
              if (kind == '转账') field('转入账户'),
              field('金额（元）'),
              field('日期 YYYYMMDD'),
              for (final d in dimensions) field(d),
              FilledButton(
                onPressed: busy ? null : save,
                child: Text(pending == null ? '确认登记' : '重试原单'),
              ),
              if (message.isNotEmpty) Text(message),
            ],
          ),
        ],
      ],
    );
  }
}
