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
    for (final u in row.uses) '${u.label} ${money(u.cents)}',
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
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  Future<void> load([ExpenseInput? row]) async {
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
      final saved = await repo.pendingExpense(widget.owner);
      if (!current) return;
      pending = saved;
      final result = await repo.authenticated((api, t) => api.expenseBooks(t));
      if (!current || await repo.diaryOwner() != widget.owner) return;
      books = result.books;
      status = books.isEmpty ? '暂无共同账本，确认伴侣关系后可登记' : '只记账，不发起支付';
    } catch (e) {
      if (!current) return;
      try {
        pending = await widget.repo.pendingExpense(widget.owner);
      } catch (_) {
        pending = null;
      }
      status = e is ApiFailure && e.code == 'invalid_input'
          ? '内容不符合要求，未入账，请刷新后重新填写'
          : e is ApiFailure &&
                ['expense_unavailable', 'expense_changed'].contains(e.code)
          ? '关系或操作已变更，未新增，请刷新'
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
                    Text(
                      '${b.active ? "家庭" : "历史"}合计 ${money(b.entries.fold<int>(0, (n, r) => n + r.cents))} 元',
                    ),
                    for (final r in b.entries)
                      if (detail(b, r).contains(query))
                        ListTile(title: Text(detail(b, r))),
                    if (!b.active) const Text('仅可查阅，已停止新增'),
                    if (b.active && pending == null)
                      _Entry(book: b, save: load),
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
