import 'ledger.dart' show Reports;

import 'dart:convert';

import 'diary_store.dart' show clipChannel;
import 'growth_movie.dart' show saveMovie;
import 'ledger_panel.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

int currentMonth() {
  final now = DateTime.now();
  return now.year * 100 + now.month;
}

bool validExpenseLabel(String value) =>
    value.trim().isNotEmpty &&
    value.runes.length <= 48 &&
    !RegExp(r'[\r\n\x00]').hasMatch(value);

int? expenseCents(String raw) {
  final s = raw.trim();
  if (!RegExp(r'^\d{1,8}(\.\d{1,2})?$').hasMatch(s)) return null;
  final a = s.split('.');
  return int.parse(a.first) * 100 +
      (a.length == 1 ? 0 : int.parse(a.last.padRight(2, '0')));
}

String money(int n) =>
    "${n < 0 ? '-' : ''}${n.abs() ~/ 100}.${(n.abs() % 100).toString().padLeft(2, '0')}";

Iterable<RefundReceipt> refundsFor(ExpenseBook b, ExpenseInput row) =>
    b.refunds.where(
      (r) =>
          r.relation == row.relation &&
          r.originalAuthor == row.author &&
          r.originalOperation == row.operation,
    );

int refunded(ExpenseBook b, ExpenseInput row) =>
    refundsFor(b, row).fold(0, (n, r) => n + r.cents);

bool involves(ReviewInput d, ExpenseInput r) =>
    d.relation == r.relation &&
    (r.author == d.author ? d.mine : d.peer) == r.operation;

ReviewInput? linkFor(ExpenseBook b, ExpenseInput r) =>
    b.reviews.where((d) => d.same && involves(d, r)).firstOrNull;

int net(ExpenseBook b, ExpenseInput row) {
  final link = linkFor(b, row);
  if (link == null) return row.cents - refunded(b, row);
  return b.entries
      .where((r) => involves(link, r))
      .fold<int>(row.cents, (n, r) => n - refunded(b, r));
}

int totalNet(ExpenseBook b) => b.entries
    .where((r) => linkFor(b, r) == null || r.author == b.owner)
    .fold<int>(0, (n, r) => n + net(b, r));

Iterable<(ExpenseInput, ExpenseInput)> candidates(ExpenseBook b) sync* {
  for (final a in b.entries) {
    if (a.author != b.owner || linkFor(b, a) != null) continue;
    for (final other in b.entries) {
      if (other.author == a.author ||
          other.cents != a.cents ||
          other.label.trim() != a.label.trim() ||
          linkFor(b, other) != null ||
          b.reviews.any((d) => involves(d, a) && involves(d, other))) {
        continue;
      }
      yield (a, other);
    }
  }
}

String detail(ExpenseBook book, ExpenseInput row) {
  final mine = row.author == book.owner;
  final a = mine ? book.name : book.peer, b = mine ? book.peer : book.name;
  final who = switch (row.beneficiary) {
    'self' => a,
    'peer' => b,
    _ => '$a、$b',
  };
  return [
    '${row.label} · ${money(row.cents)} 元',
    '消费月份 ${row.month == 0 ? '待核对' : row.month} · 记账人 $a · 受益人 $who',
    if (row.ownPaid > 0) '$a 付款 ${money(row.ownPaid)}',
    if (row.peerPaid > 0) '$b 付款 ${money(row.peerPaid)}',
    '原单 ${row.operation}',
    for (final u in row.uses) '${u.label} ${money(u.cents)}',
    for (final r in refundsFor(book, row))
      '退款 ${money(r.cents)} 元 · ${r.author == book.owner ? book.name : book.peer} · ${DateTime.parse(r.recorded).toLocal()}\n退款编号 ${r.operation}',
    for (final d in book.reviews.where((d) => involves(d, row)))
      '${d.same ? "同一笔已关联" : "两次购买已分别保留"} · 对方原单 ${row.author == d.author ? d.peer : d.mine}',
    '${linkFor(book, row) == null ? "" : "两单共计，"}净支出 ${money(net(book, row))} 元',
  ].join('\n');
}

class Expenses extends StatefulWidget {
  const Expenses({super.key, required this.repo, required this.owner});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Expenses> createState() => _ExpensesState();
}

class _ExpensesState extends State<Expenses> {
  List<ExpenseBook> books = [];
  ExpenseBooks? snapshot;
  List<SharedPurchase> inbox = [];
  Timer? recheck;
  int inboxRevision = 0;

  void clearInbox() {
    inboxRevision++;
    recheck?.cancel();
    inbox = [];
  }

  // Revalidate only received amounts. Leave the owner's drafts untouched.
  void watchInbox(List<SharedPurchase> items) {
    clearInbox();
    if (!expanded || items.isEmpty) return;
    inbox = items;
    final request = inboxRevision;
    recheck = Timer(const Duration(seconds: 8), () async {
      List<SharedPurchase> confirmed = [];
      var failed = false;
      try {
        final response = await widget.repo
            .authenticated((api, t) => api.purchaseInbox(t))
            .timeout(const Duration(seconds: 4));
        confirmed = response.received;
      } catch (_) {
        failed = true;
      }
      if (!current || request != inboxRevision || !foreground) return;
      setState(() {
        watchInbox(confirmed);
        if (confirmed.isEmpty) status = failed ? '无法核对，已隐藏收到的代购，请刷新' : '分享已结束';
      });
    });
  }

  bool exporting = false;
  Future<void> saveReport(
    String snapshot,
    String csv,
    bool Function() active,
  ) async {
    if (exporting || !current || !active()) return;
    exporting = true;
    final owner = widget.owner;
    var message = '保存未确认，请检查所选目录';
    Future<void> verify() async {
      if (!current || widget.owner != owner) throw StateError('会话变化');
      final data = await widget.repo.ledger(owner);
      if (!current || widget.owner != owner || data.snapshot != snapshot) {
        throw StateError('快照变化');
      }
    }

    try {
      final ok = await saveMovie(
        choose: () async =>
            active() &&
            await clipChannel.invokeMethod<bool>('pickStories') == true,
        check: verify,
        write: () => clipChannel.invokeMethod<void>('writeStory', {
          'name': 'Copy.csv',
          'bytes': utf8.encode(csv),
          'append': false,
        }),
        finish: (keep) => clipChannel.invokeMethod<void>('finishStories', keep),
      );
      message = ok ? '已保存并回读 Stories 子目录中的 Copy.csv' : '未选择目录，未保存';
    } catch (_) {
    } finally {
      exporting = false;
      if (mounted && current && widget.owner == owner) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  bool masked = true, foreground = true, expanded = false, saving = false;
  int epoch = 0;
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (!current) return;
        final visible = state == AppLifecycleState.resumed;
        if (visible == foreground) return;
        setState(() {
          foreground = visible;
          epoch++;
          clearInbox();
          snapshot = null;
          books = [];
          masked = true;
        });
        if (visible && expanded && !busy) load();
      },
    );
  }

  @override
  void dispose() {
    clearInbox();
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> toggle(bool value) async {
    setState(() {
      saving = true;
      masked = true;
      query = '';
    });
    try {
      await widget.repo.hideAmounts(widget.owner, value);
      if (current && foreground && !value && !busy) {
        saving = false;
        await load();
      }
    } catch (_) {
      if (current) setState(() => status = '遮挡设置保存失败，请重试');
    } finally {
      if (current) setState(() => saving = false);
    }
  }

  Widget shareButton(ExpenseInput row, ExpenseRecipient target) {
    final version =
        snapshot!.shares
            .where(
              (s) =>
                  s.operation == row.operation &&
                  s.member == target.member &&
                  s.relation == row.relation,
            )
            .firstOrNull
            ?.version ??
        0;
    final name = '${target.nickname} · 秧秧 ID ${target.yangyangId}';
    return TextButton(
      onPressed: busy
          ? null
          : () => load(
              null,
              null,
              null,
              null,
              null,
              null,
              ShareExpense(
                relation: row.relation,
                author: row.author,
                operation: row.operation,
                member: target.member,
                version: version + 1,
              ),
            ),
      child: Text(version.isOdd ? '撤回分享 · $name' : '只分享这笔原单金额给 $name'),
    );
  }

  bool busy = false;
  String status = '', query = '';
  BudgetAction? queued, selection;
  BudgetView? resultBudget;
  ExpenseInput? pending;
  RefundInput? retry;
  ReviewInput? decision;
  SettlementInput? settlement;
  SplitInput? split;
  bool get canAdd =>
      queued == null &&
      settlement == null &&
      split == null &&
      decision == null &&
      pending == null &&
      retry == null;
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  Future<void> load([
    ExpenseInput? row,
    RefundInput? refund,
    ReviewInput? review,
    SplitInput? allocation,
    SettlementInput? receipt,
    BudgetAction? action,
    ShareExpense? share,
  ]) async {
    if (busy || !current || !foreground) return;
    final generation = epoch;
    setState(() {
      busy = true;
      clearInbox();
      snapshot = null;
      query = '';
      status = '正在核对账本';
      books = [];
    });
    try {
      final repo = widget.repo;
      resultBudget = null;
      if (share != null) await repo.shareExpense(widget.owner, share);
      final hidden = await repo.amountsHidden(widget.owner);
      if (!current) return;
      if (epoch == generation && !saving) masked = hidden;
      if (action != null) {
        selection = action;
        resultBudget = await repo.saveBudget(widget.owner, action);
      }
      queued = await repo.pendingBudget(widget.owner);
      if (row != null) await repo.saveExpense(widget.owner, row);
      if (refund != null) await repo.saveRefund(widget.owner, refund);
      if (review != null) await repo.saveReview(widget.owner, review);
      if (allocation != null) await repo.saveSplit(widget.owner, allocation);
      if (receipt != null) await repo.saveSettlement(widget.owner, receipt);
      settlement = await repo.pendingSettlement(widget.owner);
      split = await repo.pendingSplit(widget.owner);
      decision = await repo.pendingReview(widget.owner);
      retry = await repo.pendingRefund(widget.owner);
      final saved = await repo.pendingExpense(widget.owner);
      if (!current) return;
      pending = saved;
      final result = await repo.authenticated((api, t) => api.expenseBooks(t));
      if (!current || await repo.diaryOwner() != widget.owner) return;
      if (!current || epoch != generation || !foreground) return;
      snapshot = result;
      watchInbox(result.received);
      books = result.books;
      status = result.received.isNotEmpty
          ? '收到的代购仅供核对原单金额'
          : books.isEmpty
          ? '暂无共同账本，确认伴侣关系后可登记'
          : '只记账，不发起支付或退款';
    } catch (e) {
      if (!current) return;
      try {
        queued = await widget.repo.pendingBudget(widget.owner);
        settlement = await widget.repo.pendingSettlement(widget.owner);
        split = await widget.repo.pendingSplit(widget.owner);
        decision = await widget.repo.pendingReview(widget.owner);
        retry = await widget.repo.pendingRefund(widget.owner);
        pending = await widget.repo.pendingExpense(widget.owner);
      } catch (_) {
        pending = null;
      }
      status = e is ApiFailure && e.code == 'refund_exceeded'
          ? '退款超过原单剩余金额，未入账，请刷新'
          : e is ApiFailure && e.code == 'invalid_input'
          ? '内容不符合要求，未入账，请刷新后重新填写'
          : e is ApiFailure &&
                ['expense_unavailable', 'expense_changed'].contains(e.code)
          ? '关系、退款或核对结果已变更，未新增，请刷新'
          : '未能核对，请重连后刷新';
    } finally {
      if (current) {
        setState(() {
          busy = false;
        });
        if (epoch != generation && foreground && expanded) load();
      }
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, _, child) => !current
        ? const SizedBox.shrink()
        : ExpansionTile(
            title: const Text('登记家庭消费'),
            leading: const Icon(Icons.receipt_long_outlined),
            onExpansionChanged: (open) {
              expanded = open;
              if (!open) clearInbox();
              if (open) load();
            },
            children: [
              Text(status),
              TextButton(
                onPressed: busy ? null : () => load(),
                child: const Text('刷新账本'),
              ),
              SwitchListTile(
                title: const Text('遮挡金额'),
                subtitle: const Text('仅影响本机显示，不改变分享权限'),
                value: masked,
                onChanged: saving || busy ? null : toggle,
              ),
              if (foreground && !busy) ...[
                LedgerPanel(
                  widget.repo,
                  widget.owner,
                  masked,
                  saveReport: saveReport,
                  key: ValueKey(widget.owner),
                ),
                for (final item in inbox)
                  ExpansionTile(
                    key: ValueKey(item.receipt),
                    title: Text(
                      '代购 · ${item.sender} · ${masked ? "••••" : money(item.cents)} 元',
                    ),
                    children: [
                      Text('原单金额 ${masked ? "••••" : money(item.cents)} 元'),
                      Text('核对编号 ${item.receipt}'),
                    ],
                  ),
                if (masked) ...[
                  if (!canAdd) const Text('有待核对的操作，解除金额遮挡后可重试'),
                  for (final b in books)
                    ExpansionTile(
                      title: Text('账本 · ${b.peer}'),
                      children: [
                        for (final r in b.entries)
                          Text('消费 · ${r.operation.substring(0, 6)} · •••• 元'),
                      ],
                    ),
                ] else ...[
                  if (queued case final q?)
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => load(null, null, null, null, null, q),
                      child: Text(
                        '重试预算核对 · ${q.month} ${q.category} ${q.label} ${money(q.cents)}',
                      ),
                    ),
                  if (settlement case final d?) ...[
                    Text(
                      '结清待核对 · ${d.paying ? "还款" : "收款"} ${money(d.cents)} 元 · 分摊 ${d.splitOperation}',
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => load(null, null, null, null, d),
                      child: const Text('重试结清'),
                    ),
                  ],
                  if (split case final d?) ...[
                    Text(
                      '分摊待核对 · 原单 ${d.originalOperation} · 承担 ${money(d.firstShare)} / ${money(d.secondShare)}',
                    ),
                    FilledButton(
                      onPressed: busy ? null : () => load(null, null, null, d),
                      child: const Text('重试分摊'),
                    ),
                  ],
                  if (decision case final d?) ...[
                    Text('待核对 · 我的原单 ${d.mine} · 对方原单 ${d.peer}'),
                    FilledButton(
                      onPressed: busy ? null : () => load(null, null, d),
                      child: Text(d.same ? '重试关联' : '重试分别保留'),
                    ),
                  ],
                  if (retry case final r?) ...[
                    Text('退款待核对 · 原单 ${r.originalOperation}'),
                    FilledButton(
                      onPressed: busy ? null : () => load(null, r),
                      child: Text('核对并重试退款 · ${money(r.cents)}'),
                    ),
                  ],
                  if (pending case final row?)
                    FilledButton(
                      onPressed: busy ? null : () => load(row),
                      child: Text('核对并重试 · ${row.label} ${money(row.cents)}'),
                    ),
                  if (books.isNotEmpty)
                    TextField(
                      key: ValueKey(books),
                      decoration: const InputDecoration(
                        labelText: '搜索人名、用途或消费',
                      ),
                      onChanged: (v) => setState(() => query = v.trim()),
                    ),
                  for (final b in books)
                    ExpansionTile(
                      key: ValueKey(b.relation),
                      title: Text(
                        '${b.active ? "共同" : "历史"}账本 · ${b.peer} · ${b.relation.substring(0, 6)}',
                      ),
                      initiallyExpanded: b.active,
                      children: [
                        Text(
                          '${b.active ? "家庭" : "历史"}合计 ${money(totalNet(b))} 元',
                        ),
                        if (b.active && canAdd && query.isEmpty)
                          _Budget(
                            b,
                            selection?.relation == b.relation
                                ? selection
                                : null,
                            selection?.relation == b.relation
                                ? resultBudget
                                : null,
                            (a) => load(null, null, null, null, null, a),
                          ),
                        if (b.active && canAdd && query.isEmpty)
                          for (final pair in candidates(b))
                            _Comparison(b, pair, (d) => load(null, null, d)),
                        for (final r in b.entries)
                          if (detail(b, r).contains(query))
                            Column(
                              key: ValueKey((r.author, r.operation)),
                              children: [
                                ListTile(title: Text(detail(b, r))),
                                if (b.active &&
                                    b.owner == r.author &&
                                    snapshot != null)
                                  for (final target in snapshot!.recipients)
                                    if (target.relation == b.relation)
                                      shareButton(r, target),
                                if (linkFor(b, r) == null ||
                                    linkFor(b, r)!.author == r.author)
                                  _Split(
                                    b,
                                    r,
                                    b.active && canAdd
                                        ? (d) => load(null, null, null, d)
                                        : null,
                                  )
                                else
                                  const Text("关联后按确认关联者的原单核对 AA"),
                                if (linkFor(b, r) == null ||
                                    linkFor(b, r)!.author == r.author)
                                  settlementPanel(
                                    b,
                                    r,
                                    b.active && canAdd
                                        ? (d) => load(null, null, null, null, d)
                                        : null,
                                  ),
                                if (b.active && canAdd && net(b, r) > 0)
                                  _Refund(
                                    book: b,
                                    row: r,
                                    save: (item) => load(null, item),
                                  ),
                              ],
                            ),
                        if (!b.active) const Text('仅可查阅，已停止新增'),
                        if (b.active && canAdd) _Entry(book: b, save: load),
                      ],
                    ),
                ],
              ],
            ],
          ),
  );
}

class _Entry extends StatefulWidget {
  const _Entry({required this.book, required this.save});
  final ExpenseBook book;
  final void Function(ExpenseInput) save;
  @override
  State<_Entry> createState() => _EntryState();
}

class _EntryState extends State<_Entry> {
  final data = <String, String>{};
  String beneficiary = 'both';
  bool split = false;
  String field(String k) => data[k]?.trim() ?? '';
  int? amount(String k) => expenseCents(field(k));
  Widget input(String k, {bool numeric = false}) => TextField(
    key: ValueKey(k),
    decoration: InputDecoration(
      labelText: k,
      errorText: !numeric && data.containsKey(k) && !validExpenseLabel(field(k))
          ? '请输入 1 至 48 个字符，组合表情按多个字符计'
          : null,
    ),
    maxLength: numeric ? null : 48,
    keyboardType: numeric
        ? const TextInputType.numberWithOptions(decimal: true)
        : TextInputType.text,
    onChanged: (v) => setState(() => data[k] = v),
  );

  @override
  Widget build(BuildContext context) {
    final b = widget.book;
    final total = amount('总额');
    final a = '我（${b.name}）实付', p = '对方（${b.peer}）实付';
    final mine = field(a).isEmpty ? 0 : amount(a),
        peer = field(p).isEmpty ? 0 : amount(p);
    final one = split ? amount('用途一金额') : total,
        two = split ? amount('用途二金额') : 0;
    final paid = total == null || mine == null || peer == null
        ? null
        : total - mine - peer;
    final used = total == null || one == null || two == null
        ? null
        : total - one - two;
    final valid =
        paid == 0 &&
        used == 0 &&
        one! > 0 &&
        (!split || (two! > 0 && validExpenseLabel(field('用途二')))) &&
        validExpenseLabel(field('消费名称')) &&
        validExpenseLabel(field('用途'));
    return Column(
      children: [
        Text('记账人 ${b.name} · 人民币元，最多两位小数'),
        input('消费名称'),
        input('总额', numeric: true),
        input(a, numeric: true),
        input(p, numeric: true),
        Text(paid == null ? '请填写有效金额' : '付款差额 ${money(paid)}'),
        input('用途'),
        SwitchListTile(
          title: const Text('拆分用途'),
          value: split,
          onChanged: (v) => setState(() {
            split = v;
            if (!v) {
              for (final key in ['用途一金额', '用途二', '用途二金额']) {
                data.remove(key);
              }
            }
          }),
        ),
        if (split) ...[
          input('用途一金额', numeric: true),
          input('用途二'),
          input('用途二金额', numeric: true),
        ],
        Text(used == null ? '请核对用途金额' : '用途差额 ${money(used)}'),
        const Text('受益人'),
        Wrap(
          children: [
            for (final e in {'self': '我', 'peer': b.peer, 'both': '双方'}.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: beneficiary == e.key,
                onSelected: (_) => setState(() => beneficiary = e.key),
              ),
          ],
        ),
        FilledButton(
          onPressed: !valid
              ? null
              : () => widget.save(
                  ExpenseInput(
                    month: currentMonth(),
                    label: field('消费名称'),
                    author: b.owner,
                    relation: b.relation,
                    operation: const Uuid().v4(),
                    cents: total!,
                    ownPaid: mine!,
                    peerPaid: peer!,
                    beneficiary: beneficiary,
                    uses: [
                      ExpenseUse(label: field('用途'), cents: one),
                      if (split) ExpenseUse(label: field('用途二'), cents: two!),
                    ],
                  ),
                ),
          child: const Text('确认记账'),
        ),
      ],
    );
  }
}

class _Refund extends StatefulWidget {
  const _Refund({required this.book, required this.row, required this.save});
  final ExpenseBook book;
  final ExpenseInput row;
  final ValueChanged<RefundInput> save;
  @override
  State<_Refund> createState() => _RefundState();
}

class _RefundState extends State<_Refund> {
  String raw = '';
  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final limit = net(widget.book, row);
    final cents = expenseCents(raw);
    final valid = cents != null && cents > 0 && cents <= limit;
    return ExpansionTile(
      maintainState: true,
      title: const Text('登记退款'),
      subtitle: Text('最多可记 ${money(limit)} 元'),
      children: [
        TextField(
          key: const ValueKey('本次退款'),
          decoration: InputDecoration(
            labelText: '本次退款（元）',
            errorText: raw.isEmpty || valid
                ? null
                : '请填写 0.01 至 ${money(limit)} 元，最多两位小数',
          ),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (v) => setState(() => raw = v),
        ),
        FilledButton(
          onPressed: !valid
              ? null
              : () => widget.save(
                  RefundInput(
                    author: widget.book.owner,
                    relation: row.relation,
                    operation: const Uuid().v4(),
                    originalAuthor: row.author,
                    originalOperation: row.operation,
                    cents: cents,
                  ),
                ),
          child: const Text('确认记录退款'),
        ),
      ],
    );
  }
}

class _Comparison extends StatelessWidget {
  const _Comparison(this.book, this.pair, this.save);
  final ExpenseBook book;
  final (ExpenseInput, ExpenseInput) pair;
  final ValueChanged<ReviewInput> save;
  @override
  Widget build(BuildContext context) {
    final (a, b) = pair;
    final first = refunded(book, a), second = refunded(book, b);
    final balance = a.cents - first - second;
    void choose(bool same) => save(
      ReviewInput(
        author: book.owner,
        relation: book.relation,
        operation: const Uuid().v4(),
        mine: a.operation,
        peer: b.operation,
        same: same,
        mineRefunded: first,
        peerRefunded: second,
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            const Text('疑似重复 · 待核对，当前按两笔计算'),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text('我记录的\n${detail(book, a)}')),
                const SizedBox(width: 12),
                Expanded(child: Text('对方记录的\n${detail(book, b)}')),
              ],
            ),
            if (balance < 0)
              const Text('两单退款合计超过一笔原款，无法关联')
            else ...[
              Text('关联后保留两张原单，合计净支出 ${money(balance)} 元，共用退款余额'),
              FilledButton(
                onPressed: () => choose(true),
                child: const Text('确认同一笔并关联'),
              ),
            ],
            TextButton(
              onPressed: () => choose(false),
              child: const Text('两次购买，分别保留'),
            ),
          ],
        ),
      ),
    );
  }
}

(int, int)? shares(int net, String mode, int a, int b, bool tailFirst) {
  if (net <= 0 || a < 0 || b < 0) return null;
  if (mode == 'amount') return a + b == net ? (a, b) : null;
  final sum = a + b;
  if (sum <= 0 || sum > 1000000 || !['ratio', 'units'].contains(mode)) {
    return null;
  }
  final x = net * a ~/ sum, y = net * b ~/ sum;
  return tailFirst ? (net - y, y) : (x, net - x);
}

String balance(String who, int paid, int share, [int adjustment = 0]) {
  final delta = paid - share + adjustment;
  return '$who 净付 ${money(paid)} · 承担 ${money(share)}\n$who${delta == 0
      ? "无需补差"
      : delta > 0
      ? "待收 ${money(delta)} 元"
      : "待还 ${money(-delta)} 元"}';
}

SplitInput? activeSplit(ExpenseBook b, ExpenseInput r) {
  final link = linkFor(b, r);
  if (link != null && link.author != r.author) return null;
  final amount = net(b, r);
  return b.splits
      .where(
        (d) =>
            d.relation == b.relation &&
            d.originalAuthor == r.author &&
            d.originalOperation == r.operation &&
            d.linked == (link != null) &&
            d.net == amount,
      )
      .firstOrNull;
}

class _Split extends StatefulWidget {
  const _Split(this.book, this.row, this.save);
  final ExpenseBook book;
  final ExpenseInput row;
  final ValueChanged<SplitInput>? save;
  @override
  State<_Split> createState() => _SplitState();
}

class _SplitState extends State<_Split> {
  String mode = 'amount', first = '', second = '', returned = '';
  bool tailFirst = true;
  static const modes = {'amount': '金额', 'ratio': '比例', 'units': '份数'};
  @override
  Widget build(BuildContext context) {
    final b = widget.book,
        r = widget.row,
        n = net(b, r),
        linked = linkFor(b, r) != null;
    final mine = r.author == b.owner;
    final a = mine ? b.name : b.peer, c = mine ? b.peer : b.name;
    final history = b.splits.where(
      (d) => d.originalAuthor == r.author && d.originalOperation == r.operation,
    );
    final saved = activeSplit(b, r);
    final adjustment = transferAdjustment(b, r);
    String result(int back, int x, int y) => [
      balance(a, r.ownPaid - back, x, adjustment),
      balance(c, r.peerPaid - (r.cents - n - back), y, -adjustment),
    ].join('\n');
    if (n == 0 && saved == null) {
      if (adjustment == 0) return const Text('已全额退款，无需分摊');
      return Column(
        children: [
          Text(
            '已全额退款 · 原付款各自退回后，${adjustment < 0 ? a : c}应返还 ${money(adjustment.abs())} 元',
          ),
          if (widget.save != null)
            FilledButton(
              onPressed: () => widget.save!(
                SplitInput(
                  author: b.owner,
                  operation: const Uuid().v4(),
                  relation: b.relation,
                  originalAuthor: r.author,
                  originalOperation: r.operation,
                  linked: linked,
                  net: 0,
                  ownReturned: r.ownPaid,
                  mode: 'amount',
                  first: 0,
                  second: 0,
                  tailFirst: true,
                  firstShare: 0,
                  secondShare: 0,
                ),
              ),
              child: const Text('核对全退后差额'),
            ),
        ],
      );
    }
    if (saved != null) {
      return Text(
        'AA 已确认 · 采用 $a 的原单 ${r.operation}\n按${modes[saved.mode]}${saved.mode == "amount" ? "" : " ${saved.first} : ${saved.second} · 尾差归${saved.tailFirst ? a : c}"}\n承担 ${money(saved.firstShare)} / ${money(saved.secondShare)} 元',
      );
    }
    if (widget.save == null) return const SizedBox.shrink();
    int parse(String v) => mode == 'amount'
        ? expenseCents(v) ?? -1
        : RegExp(r'^\d{1,7}$').hasMatch(v)
        ? int.parse(v)
        : -1;
    final x = parse(first),
        y = parse(second),
        parts = shares(n, mode, x, y, tailFirst);
    final back = n == r.cents ? 0 : expenseCents(returned) ?? -1;
    final other = r.cents - n - back;
    final valid =
        back >= 0 && back <= r.ownPaid && other >= 0 && other <= r.peerPaid;
    Widget field(String key, String label, ValueChanged<String> change) =>
        TextField(
          key: ValueKey(key),
          decoration: InputDecoration(labelText: label),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (v) => setState(() => change(v)),
        );
    return ExpansionTile(
      maintainState: true,
      title: const Text('AA 分摊'),
      children: [
        if (history.isNotEmpty) const Text('退款或关联已变化，旧分摊失效，请重新核对'),
        Text(
          '采用 $a 记录的原单 ${r.operation}\n$a 实付 ${money(r.ownPaid)}，$c 实付 ${money(r.peerPaid)}\n${r.uses.map((u) => "${u.label} ${money(u.cents)}").join("、")}\n净支出 ${money(n)} 元，仅记账',
        ),
        if (n != r.cents) ...[
          field('到账', '$a 收到退款（元）', (v) => returned = v),
          Text(valid ? '$c 收到退款 ${money(other)} 元' : '请核对到账金额，不超过各自实付'),
        ],
        Wrap(
          children: [
            for (final m in modes.entries)
              ChoiceChip(
                label: Text(m.value),
                selected: mode == m.key,
                onSelected: (_) => setState(() {
                  if (mode == m.key) return;
                  mode = m.key;
                  first = second = '';
                }),
              ),
          ],
        ),
        if (mode != 'amount') const Text('输入整数权重，合计 1 至 1000000'),
        field('${mode}A', '$a 承担${modes[mode]}', (v) => first = v),
        field('${mode}B', '$c 承担${modes[mode]}', (v) => second = v),
        if (mode != 'amount')
          SwitchListTile(
            title: Text('不足一分向下取整，余分归${tailFirst ? a : c}'),
            value: tailFirst,
            onChanged: (v) => setState(() => tailFirst = v),
          ),
        if (parts == null)
          const Text('承担合计须等于净支出，请核对金额或权重')
        else if (valid)
          Text(result(back, parts.$1, parts.$2)),
        FilledButton(
          onPressed: parts == null || !valid
              ? null
              : () => widget.save!(
                  SplitInput(
                    author: b.owner,
                    operation: const Uuid().v4(),
                    relation: b.relation,
                    originalAuthor: r.author,
                    originalOperation: r.operation,
                    linked: linked,
                    net: n,
                    ownReturned: back,
                    mode: mode,
                    first: x,
                    second: y,
                    tailFirst: tailFirst,
                    firstShare: parts.$1,
                    secondShare: parts.$2,
                  ),
                ),
          child: const Text('确认分摊'),
        ),
      ],
    );
  }
}

Widget settlementPanel(
  ExpenseBook b,
  ExpenseInput row,
  ValueChanged<SettlementInput>? send,
) {
  final active = activeSplit(b, row);
  final first = row.author == b.owner ? b.name : b.peer,
      second = row.author == b.owner ? b.peer : b.name;
  final due =
      transferAdjustment(b, row) +
      row.ownPaid -
      (active?.ownReturned ?? 0) -
      (active?.firstShare ?? 0);
  final lines = <Widget>[];
  bool waiting = false;
  for (final (d, events) in settlementHistory(b, row)) {
    if (events.isEmpty) continue;
    final e = events.first;
    final who = e.author == b.owner ? b.name : b.peer;
    if (events.length == 2) {
      final payer = events.firstWhere((r) => r.paying);

      lines.add(
        Text(
          '${payer.author == b.owner ? b.name : b.peer}已还 ${money(payer.cents)} 元 · 双方已确认',
        ),
      );
    } else {
      waiting = waiting || d == active && e.author == b.owner;
      lines.add(
        Text(
          '$who已确认${e.paying ? "还款" : "收款"} ${money(e.cents)} 元 · ${d == active ? (e.paying ? "待确认收款" : "待确认还款") : "旧分摊失效，未抵扣，请核对实际往来"}',
        ),
      );
    }
  }
  if (active != null) {
    final paying = (due < 0) == (row.author == b.owner);
    final amount = money(due.abs());
    lines.add(
      Text(
        due == 0
            ? '双方待结 0.00 元'
            : '${due > 0 ? first : second}待收 $amount 元\n${due > 0 ? second : first}待还 $amount 元',
      ),
    );
    if (due != 0 && !waiting && send != null) {
      lines.add(const Text('结清垫款 · 仅记录已发生的款项，双方确认后抵扣'));
      lines.add(
        FilledButton(
          onPressed: () => send(
            SettlementInput(
              author: b.owner,
              operation: const Uuid().v4(),
              relation: b.relation,
              splitAuthor: active.author,
              splitOperation: active.operation,
              paying: paying,
              cents: due.abs(),
            ),
          ),
          child: Text(paying ? '确认已还 $amount 元' : '确认已收 $amount 元'),
        ),
      );
    }
  }
  return Column(children: lines);
}

Iterable<(SplitInput, List<SettlementInput>)> settlementHistory(
  ExpenseBook b,
  ExpenseInput row,
) sync* {
  final link = linkFor(b, row);
  final seen = <(String, String)>{};
  for (final d in b.splits) {
    if (d.relation != b.relation ||
        !(link == null
            ? d.originalAuthor == row.author &&
                  d.originalOperation == row.operation
            : b.entries.any(
                (r) =>
                    involves(link, r) &&
                    r.author == d.originalAuthor &&
                    r.operation == d.originalOperation,
              ))) {
      continue;
    }
    if (!seen.add((d.author, d.operation))) continue;
    final events = b.settlements.where(
      (e) =>
          e.relation == b.relation &&
          e.splitAuthor == d.author &&
          e.splitOperation == d.operation,
    );

    yield (d, {for (final e in events) e.author: e}.values.toList());
  }
}

int transferAdjustment(ExpenseBook b, ExpenseInput row) {
  int sum = 0;
  for (final (_, events) in settlementHistory(b, row)) {
    if (events.length != 2) continue;
    final payer = events.firstWhere((r) => r.paying);
    sum += payer.author == row.author ? payer.cents : -payer.cents;
  }
  return sum;
}

class _Budget extends StatefulWidget {
  const _Budget(this.book, this.last, this.view, this.submit);
  final ExpenseBook book;
  final BudgetAction? last;
  final BudgetView? view;
  final ValueChanged<BudgetAction> submit;
  @override
  State<_Budget> createState() => _BudgetState();
}

class _BudgetState extends State<_Budget> {
  late String category = widget.last?.category ?? '日用品',
      month = (widget.last?.month ?? currentMonth()).toString();
  String label = '', error = '';
  final amount = TextEditingController();
  final destination = TextEditingController();

  @override
  void dispose() {
    amount.dispose();
    destination.dispose();
    super.dispose();
  }

  void clearDraft() {
    amount.clear();
    destination.clear();
    label = error = '';
    checking = null;
  }

  BudgetAction? checking;
  void send(String action, {BudgetAction? plan, ExpenseInput? entry}) {
    final period = int.tryParse(month) ?? 0;
    final cents =
        ['transfer', 'paid', 'reserve', 'limit', 'threshold'].contains(action)
        ? expenseCents(amount.text)
        : 0;
    if (!validExpenseLabel(category) ||
        period < 190001 ||
        period > 999912 ||
        period % 100 < 1 ||
        period % 100 > 12 ||
        cents == null ||
        cents == 0 && ['paid', 'reserve', 'limit'].contains(action) ||
        ['reserve', 'wish'].contains(action) &&
            !validExpenseLabel(plan?.label ?? label)) {
      setState(() => error = '请核对月份、分类、金额和预留名称');
      return;
    }
    if (action == 'transfer') {
      if (!validExpenseLabel(destination.text) ||
          destination.text.trim() == category.trim()) {
        setState(() => error = '请填写不同的调入分类');
        return;
      }
      if (cents <= 0 || cents > widget.view!.available) {
        setState(() => error = '调拨金额须大于零且不超过可安排金额');
        return;
      }
    }
    final book = widget.book;
    widget.submit(
      BudgetAction(
        author: book.owner,
        relation: book.relation,
        operation: const Uuid().v4(),
        month: period,
        category: category.trim(),
        action: action,
        label: action == 'transfer'
            ? destination.text.trim()
            : ['reserve', 'wish'].contains(action)
            ? (plan?.label ?? label.trim())
            : '',
        cents: cents,
        target: plan?.operation ?? entry?.operation ?? book.relation,
        creator: plan?.author ?? entry?.author ?? book.owner,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.view;
    final matches =
        month == widget.last?.month.toString() &&
        category == widget.last?.category;
    return ExpansionTile(
      initiallyExpanded: v != null,
      title: const Text('查看分类预算'),
      children: [
        TextFormField(
          initialValue: month,
          decoration: const InputDecoration(labelText: '预算月份（年月六位）'),
          onChanged: (x) => setState(() {
            month = x;
            clearDraft();
          }),
        ),
        TextFormField(
          initialValue: category,
          decoration: const InputDecoration(labelText: '用途分类'),
          onChanged: (x) => setState(() {
            category = x;
            clearDraft();
          }),
        ),
        TextButton(onPressed: () => send('view'), child: const Text('核对本月预算')),
        error.isEmpty ? const SizedBox.shrink() : Text(error),
        if (v != null && matches) ...[
          Text('家庭月预算 ${money(v.familyLimit)} 元'),
          Text(!v.configured ? '未设置月预算' : '月预算 ${money(v.limit)} 元'),
          Text('已花 ${money(v.spent)} 元'),
          Text('计划预留 ${money(v.reserved)} 元'),
          Text('可安排 ${!v.configured ? "待设预算" : "${money(v.available)} 元"}'),
          if (v.alert)
            TextButton(
              onPressed: () => send('ack'),
              child: const Text('已花与预留合计达到你的提醒金额 · 知道了'),
            ),
          for (final p in v.deliveries)
            TextButton(
              onPressed: () => send('received', plan: p),
              child: Text('确认收货 · ${p.label}'),
            ),
          Text(
            '本人提醒金额 ${v.threshold == 0 ? "未开启" : money(v.threshold)} · 当月只提醒一次',
          ),
          for (final r in v.undated)
            TextButton(
              onPressed: () => send('date', entry: r),
              child: Text('旧账未计入 · ${r.label} ${money(r.cents)} · 确认归入 $month'),
            ),
          const Text('待购不自动预留，收货不扣款。实付按本人付款、双方受益记账。'),
          TextFormField(
            controller: amount,
            decoration: const InputDecoration(labelText: '预算、提醒、预留或实付金额（元）'),
            onChanged: (x) => setState(() {
              error = '';
            }),
          ),
          if (v.needsDate) const Text('调拨前请先核对涉及本分类的旧账月份'),
          if (v.configured && v.available > 0 && !v.needsDate) ...[
            TextFormField(
              controller: destination,
              decoration: const InputDecoration(labelText: '调入分类'),
              onChanged: (x) => setState(() {
                error = '';
              }),
            ),
            const Text('按上方金额调拨本月额度，未设预算的分类从零起算。收支不变。'),
            TextButton(
              onPressed: () => send('transfer'),
              child: const Text('调拨预算'),
            ),
          ],
          Wrap(
            children: [
              TextButton(
                onPressed: () => send('limit'),
                child: const Text('设置月预算'),
              ),
              TextButton(
                onPressed: () => send('threshold'),
                child: const Text('设置本人提醒（0 关闭）'),
              ),
            ],
          ),
          TextFormField(
            initialValue: label,
            decoration: const InputDecoration(labelText: '预留名称'),
            onChanged: (x) => label = x,
          ),
          TextButton(
            onPressed: () => send('reserve'),
            child: const Text('添加计划预留'),
          ),
          TextButton(onPressed: () => send('wish'), child: const Text('仅添加待购')),
          for (final p in v.plans) ...[
            if (p.action == 'wish')
              TextButton(
                onPressed: () => send('reserve', plan: p),
                child: Text('待购 ${p.label} · 设置预留'),
              )
            else
              Text('${p.label} · 预留 ${money(p.cents)} 元'),
            Wrap(
              children: [
                TextButton(
                  onPressed: () => send('cancel', plan: p),
                  child: const Text('取消并释放'),
                ),
                TextButton(
                  onPressed: () => setState(() => checking = p),
                  child: const Text('核对付款'),
                ),
              ],
            ),
            if (checking == p) ...[
              const Text('先核对账本。已登记请只释放预留，未登记请在上方填写实付金额。'),
              for (final r in widget.book.entries.where(
                (r) => r.label.trim() == p.label.trim(),
              ))
                Text('${r.month} · ${r.label} ${money(r.cents)} 元'),
              FilledButton(
                onPressed: () => send('paid', plan: p),
                child: const Text('确认未登记，实付替换预留'),
              ),
            ],
          ],
        ],
      ],
    );
  }
}
