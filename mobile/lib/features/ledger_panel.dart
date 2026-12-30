import "dart:convert";
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'expenses.dart' show expenseCents, money;
import 'identity/data/identity_repository.dart';
import 'ledger.dart';
import 'loan_panel.dart';
part 'report_panel.dart';

class LedgerPanel extends StatefulWidget {
  const LedgerPanel(
    this.repo,
    this.owner,
    this.masked, {
    required this.saveReport,
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final bool masked;
  final Future<void> Function(String, String, bool Function()) saveReport;
  @override
  State<LedgerPanel> createState() => _LedgerPanelState();
}

class _LedgerPanelState extends State<LedgerPanel> {
  Ledger? data;
  Timer? check;
  int generation = 0;
  void hideGoal() {
    generation++;
    check?.cancel();
    progress = null;
  }

  Future<void> refreshGoal(int epoch) async {
    if (!mounted || progress == null || epoch != generation) return;
    try {
      final current = await widget.repo
          .savingsProgress(widget.owner, value('家庭成员秧秧 ID'))
          .timeout(const Duration(seconds: 3));
      if (mounted && epoch == generation && progress != current) {
        setState(hideGoal);
      }
    } catch (_) {
      if (mounted && epoch == generation) setState(hideGoal);
    }
  }

  ({
    int target,
    int total,
    bool manager,
    bool shared,
    bool contribute,
    String version,
  })?
  progress;
  Future<void> goal(String action) async {
    if (busy) return;
    final epoch = ++generation;
    check?.cancel();
    final version = progress?.version ?? '';
    setState(() {
      busy = true;
      progress = null;
      message = '';
    });
    try {
      final updated = await widget.repo.savingsProgress(
        widget.owner,
        value('家庭成员秧秧 ID'),
        action: action,
        cents: expenseCents(value('目标或贡献金额（元）')) ?? 0,
        version: version,
      );
      if (!mounted || generation != epoch) return;
      progress = updated;
      if (updated != null) {
        check = Timer.periodic(
          const Duration(seconds: 4),
          (_) => refreshGoal(epoch),
        );
      }
      control('目标或贡献金额（元）').clear();
      if (progress == null) message = '没有已授权进度';
    } catch (_) {
      message = '请联网重新核对成员、金额和进度';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget commonGoal() => ExpansionTile(
    title: const Text('共同存钱目标'),
    onExpansionChanged: (open) {
      if (!open) {
        setState(hideGoal);
      }
    },
    children: [
      const Text('每对成员本机一个目标。联网核对家庭，默认仅本人。授权进度只读，允许贡献可追加。仅模拟，不扣款。'),
      field('家庭成员秧秧 ID'),
      field('目标或贡献金额（元）'),
      if (progress case final p?)
        Text(
          '已存 ¥${amount(p.total)} / ¥${amount(p.target)} · ${p.contribute
              ? "可贡献"
              : p.shared
              ? "只读"
              : "仅本人"}',
        ),
      Wrap(
        children: [
          for (final op in [
            '读取',
            if (progress?.manager ?? true) '设目标',
            if (progress != null && (progress!.manager || progress!.contribute))
              '贡献',
            if (progress?.manager ?? false) ...['授权进度', '允许贡献'],
            if ((progress?.manager ?? false) && progress!.shared) '撤权',
          ])
            TextButton(
              onPressed: busy ? null : () => goal(op),
              child: Text(op),
            ),
        ],
      ),
    ],
  );

  String book = '', account = '', kind = '支出', message = '';
  bool family = true, private = true, busy = false;
  Posting? pending;
  PlanOrder? draft;
  String preview = '';
  Widget envelopes(Ledger l, BudgetMonth k, int end) {
    final locked = busy || pending != null;
    void apply(String op) {
      final name = value('信封用途');
      final n = expenseCents(value('分配或储蓄总额（元）')) ?? 0;
      final order = l.order(
        const Uuid().v4(),
        op,
        k.$1,
        k.$2,
        end,
        ['结转', '释放储蓄', '释放信封'].contains(op) ? 1 : n,
        int.tryParse(value('储蓄期数')) ?? 0,
        name,
      );
      if (op != '储蓄') {
        load(order);
        return;
      }
      try {
        final next = Ledger(l.encode())..post(order);
        final lines = <String>[];
        for (var i = 0; i < order.count; i++) {
          final m = shiftMonth(k, i);
          final due = l.budget(m.$1, m.$2, m.$3).$2;
          lines.add(
            '${m.$3} 待付 ¥${amount(due)} · 本计划 ¥${amount(next.savings[m]![(k.$3, name)]!)} · 可安排 ¥${amount(next.available(m))}',
          );
        }
        setState(() {
          draft = order;
          preview = lines.join('\n');
        });
      } on StateError catch (e) {
        setState(() {
          message = e.message;
          draft = null;
        });
      }
    }

    return ExpansionTile(
      key: ValueKey(('envelopes', k)),
      title: const Text('储蓄与预算信封'),
      children: [
        Text(
          '收入待分配 ¥${amount(l.unassigned(k))} · 已分配 ¥${amount(l.allocated(k))}',
        ),
        Text('上期转入 ¥${amount(l.incoming(k))} · 储蓄预留 ¥${amount(l.saved(k))}'),
        const Text('待分配只统计当月收入用途，不代表余额。已有月预算优先，否则按信封合计。结转只将剩余额度移至下月，补录后重算。'),
        for (final e
            in l.envelopes[k]?.entries ?? const <MapEntry<String, int>>[])
          Text('${e.key} ¥${amount(e.value)}'),
        for (final e
            in l.savings[k]?.entries ?? const <MapEntry<(int, String), int>>[])
          Text('${e.key.$2} · ${e.key.$1} 起 · 本期 ¥${amount(e.value)}'),
        field('信封用途'),
        field('分配或储蓄总额（元）'),
        field('储蓄期数'),
        const Text('以截止月起算，同用途同起月会替换整份计划。释放请选原起月。试算不记账。'),
        Wrap(
          children: [
            for (final op in ['分配', '释放信封', '结转', '储蓄', '释放储蓄'])
              TextButton(
                onPressed: locked ? null : () => apply(op),
                child: Text(op == '储蓄' ? '试算储蓄' : op),
              ),
          ],
        ),
        if (draft != null &&
            draft!.book == book &&
            draft!.account == k.$2 &&
            draft!.date == end) ...[
          Text(preview),
          TextButton(
            onPressed: locked ? null : () => load(draft!),
            child: const Text('确认预留'),
          ),
          TextButton(
            onPressed: locked
                ? null
                : () => setState(() {
                    draft = null;
                  }),
            child: const Text('取消试算'),
          ),
        ],
      ],
    );
  }

  final inputs = <String, TextEditingController>{};
  static const dimensions = ['人', '项目', '商户', '标签'];
  TextEditingController control(String label) =>
      inputs.putIfAbsent(label, () => TextEditingController());
  String value(String label) => control(label).text.trim();
  @override
  void dispose() {
    hideGoal();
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
    onChanged: (_) => setState(() {
      if (label == "家庭成员秧秧 ID") hideGoal();
      draft = null;
    }),
  );
  Future<void> load([Posting? entry]) async {
    if (busy) return;
    setState(() {
      draft = null;
      busy = true;
      message = '';
    });
    try {
      final next = await widget.repo.ledger(widget.owner, entry);
      if (!mounted) return;
      data = next;
      if (const {'礼金关联', '回礼提醒', '收到回礼'}.contains(entry?.kind)) {
        pending = null;
        clearGift();
        message = '已保存到本机';
        return;
      }
      if (entry?.kind == '纠错') {
        pending = null;
        message = '纠错已记录';
        return;
      }
      if (entry != null && loanKinds.contains(entry.kind)) {
        pending = null;
        message = '已核对往来';
        return;
      }
      if (entry is PlanOrder) {
        pending = null;
        message = '计划已更新';
        for (final label in ['计划或实收付金额（元）', '首期或实收付日 YYYYMMDD', '期数 1–120']) {
          control(label).clear();
        }
      } else if (entry != null) {
        clearGift();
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

  String selectedGift = '';
  static const giftLabels = [
    '来往人编号',
    '姓名',
    '场合',
    '关系备注',
    '回礼日期 YYYYMMDD',
    '实收回礼（元）',
  ];
  void clearGift() {
    selectedGift = '';
    for (final key in giftLabels) {
      inputs[key]?.clear();
    }
  }

  @override
  void didUpdateWidget(LedgerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.masked || widget.owner != oldWidget.owner) clearGift();
  }

  Widget exchanges(Ledger l) {
    void record(Posting row, String action) {
      final linking = action == '礼金关联';
      final date = linking
          ? row.date
          : int.tryParse(value('回礼日期 YYYYMMDD')) ?? 0;
      if (action == '收到回礼' && date > dayNumber(DateTime.now())) {
        setState(() => message = '未来回礼只能留提醒');
        return;
      }
      load(
        Posting(
          const Uuid().v4(),
          book,
          account,
          action,
          action == '收到回礼' ? (expenseCents(value('实收回礼（元）')) ?? 0) : 0,
          date,
          linking
              ? [
                  for (final label in ['来往人编号', '姓名', '场合', '关系备注'])
                    value(label),
                ]
              : [],
          row.id,
          private: row.private,
        ),
      );
    }

    final enabled = !busy && pending == null;
    return ExpansionTile(
      title: const Text('礼金与往来'),
      onExpansionChanged: (open) {
        if (!open) setState(clearGift);
      },
      children: [
        const Text('仅本机记账。同名请使用不同编号。关联后原支出和回礼不可修改或删除。'),
        for (final row in l.find(book, account, null, 1, [], family: family))
          if (row.kind == '支出' &&
              (l.editable(row) || l.gifts.containsKey(row.id)))
            Column(
              children: [
                Text('${row.date} · ¥${amount(row.cents)} · 单号 ${row.id}'),
                TextButton(
                  onPressed: enabled
                      ? () => setState(() {
                          clearGift();
                          selectedGift = row.id;
                        })
                      : null,
                  child: const Text('选择这笔支出'),
                ),
                if (selectedGift == row.id) ...[
                  if (!l.gifts.containsKey(row.id))
                    for (final label in giftLabels.take(4)) field(label)
                  else if (!l.giftReceipts.containsKey(row.id))
                    for (final label in giftLabels.skip(4)) field(label),
                  if (l.gifts[row.id] case final gift?) ...[
                    Text(gift.fields.join(' · ')),
                    if (l.giftReceipts[row.id] case final paid?)
                      Text('${paid.date} 已收回礼 ¥${amount(paid.cents)}')
                    else ...[
                      if (l.giftReminders[row.id] case final reminder?)
                        Text('${reminder.date} 提醒 · 未入账'),
                      for (final action in ['回礼提醒', '收到回礼'])
                        TextButton(
                          onPressed: enabled ? () => record(row, action) : null,
                          child: Text(action),
                        ),
                    ],
                  ] else
                    TextButton(
                      onPressed: enabled ? () => record(row, '礼金关联') : null,
                      child: const Text('关联原支出'),
                    ),
                ],
              ],
            ),
      ],
    );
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
        [for (final d in dimensions) value(d), value('消费类别')],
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
    final limit =
        l.limits[key] ??
        (l.allocated(key) + l.incoming(key) + l.saved(key) > 0 ? 0 : null);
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
            '可安排 ${limit == null ? "待设预算" : "¥${amount(l.available(key))}"}',
          ),
          envelopes(l, key, end),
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
        if (!open) clearGift();
        if (open && data == null) load();
      },
      children: [
        const Text('仅本人本机，不同步。家庭合计只统计所选本机账本的家庭账户。共同消费在下方单列，请勿重复补记。'),
        if (message.isNotEmpty) Text(message),
        if (l == null && !busy)
          TextButton(onPressed: () => load(), child: const Text('重新读取')),
        if (l != null) ...[
          if (!widget.masked) commonGoal(),
          if (!widget.masked)
            LoanPanel(
              key: ValueKey((widget.owner, book, family)),
              ledger: l,
              book: book,
              family: family,
              save: load,
              locked: busy || pending != null,
            ),
          Wrap(
            children: [
              for (final b in l.visibleBooks(family))
                ChoiceChip(
                  label: Text(b),
                  selected: b == book,
                  onSelected: (_) => setState(() {
                    book = b;
                    clearGift();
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
                    clearGift();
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
                  onSelected: (v) => setState(() {
                    clearGift();
                    account = v ? a : '';
                  }),
                ),
            ],
          ),
          if (accounts.contains(account)) ...[
            if (!widget.masked)
              _ReportPanel(
                this,
                l,
                key: ValueKey((widget.owner, book, account, family, l)),
              ),
            if (!widget.masked) exchanges(l),
            periods(l, account),
          ] else if (accounts.isNotEmpty)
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
                  clearGift();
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
              field('消费类别'),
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
