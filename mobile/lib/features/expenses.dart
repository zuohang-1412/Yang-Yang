import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';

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
    '记账人 $a · 受益人 $who',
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
  bool busy = false;
  String status = '', query = '';
  ExpenseInput? pending;
  RefundInput? retry;
  ReviewInput? decision;
  bool get canAdd => decision == null && pending == null && retry == null;
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  Future<void> load([
    ExpenseInput? row,
    RefundInput? refund,
    ReviewInput? review,
  ]) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      query = '';
      status = '正在核对账本';
      books = [];
    });
    try {
      final repo = widget.repo;
      if (row != null) await repo.saveExpense(widget.owner, row);
      if (refund != null) await repo.saveRefund(widget.owner, refund);
      if (review != null) await repo.saveReview(widget.owner, review);
      decision = await repo.pendingReview(widget.owner);
      retry = await repo.pendingRefund(widget.owner);
      final saved = await repo.pendingExpense(widget.owner);
      if (!current) return;
      pending = saved;
      final result = await repo.authenticated((api, t) => api.expenseBooks(t));
      if (!current || await repo.diaryOwner() != widget.owner) return;
      books = result.books;
      status = books.isEmpty ? '暂无共同账本，确认伴侣关系后可登记' : '只记账，不发起支付或退款';
    } catch (e) {
      if (!current) return;
      try {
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
              if (open) load();
            },
            children: [
              Text(status),
              TextButton(
                onPressed: busy ? null : () => load(),
                child: const Text('刷新账本'),
              ),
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
                  decoration: const InputDecoration(labelText: '搜索人名、用途或消费'),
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
                    Text('${b.active ? "家庭" : "历史"}合计 ${money(totalNet(b))} 元'),
                    if (b.active && canAdd && query.isEmpty)
                      for (final pair in candidates(b))
                        _Comparison(b, pair, (d) => load(null, null, d)),
                    for (final r in b.entries)
                      if (detail(b, r).contains(query))
                        Column(
                          key: ValueKey((r.author, r.operation)),
                          children: [
                            ListTile(title: Text(detail(b, r))),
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
