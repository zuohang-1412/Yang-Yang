part of 'shopping.dart';

class _SalePanel extends StatefulWidget {
  const _SalePanel(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_SalePanel> createState() => _SalePanelState();
}

class _SalePanelState extends State<_SalePanel> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const labels = ["批次（换新填新批次）", "问题或评价", "到账金额（元）"];
  final inputs = List.generate(labels.length, (_) => TextEditingController());
  String message = '';
  List<Posting> rows = [];
  Posting? chosen;
  bool busy = false, locked = false;
  Ledger book = Ledger();
  bool get active =>
      mounted &&
      !locked &&
      revision == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    signals.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    run();
  }

  void lock() {
    if (!mounted) return;
    setState(() {
      locked = true;
      for (final c in inputs) {
        c.clear();
      }
      rows = [];
      chosen = null;
      message = '';
      book = Ledger();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    signals.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> run([String action = '刷新订单']) async {
    if (busy || !active) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final order = chosen;
      Posting? entry;
      if (action != '刷新订单' && order != null) {
        final amount = inputs.last.text.trim();
        final n = book.sales[order.id]?.events.length ?? 0;
        final id = sha256.convert(utf8.encode(jsonEncode(['售后', order.id, n])));
        entry = Posting(
          'sale-$id',
          order.book,
          order.account,
          '售后',
          amount.isEmpty ? 0 : unitCents(amount) ?? -1,
          dayNumber(DateTime.now()),
          [action, inputs.first.text.trim(), inputs[1].text.trim()],
          order.id,
        );
      }
      final next = await widget.repo.ledger(widget.owner, entry);
      if (!active) return;
      book = next;
      rows = book.saleOrders.toList().reversed.toList();
      pick(entry == null ? null : rows.singleWhere((r) => r.id == entry!.to));
      if (entry != null) message = '已记录$action';
    } on StateError catch (e) {
      message = e.message;
    } catch (_) {
      message = '记录未确认，请刷新订单核对后再试';
    } finally {
      if (active) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  void pick(Posting? row) {
    chosen = row;
    message = '';
    for (final c in inputs) {
      c.clear();
    }
    if (row != null) inputs.first.text = book.sales[row.id]?.current ?? '';
  }

  @override
  Widget build(BuildContext context) {
    if (!active) return const Text('已锁定，请退出重进');
    final order = chosen;
    final h = book.sales[order?.id] ?? SaleHistory();
    final money = GroupPurchase.money;
    final left = (order?.cents ?? 0) - h.returnedCents;
    Widget button(String label) => TextButton(
      onPressed: busy ? null : () => run(label),
      child: Text(label),
    );
    return Column(
      children: [
        const Text('仅本人本机核对。请先在账本记一笔支出，每单一条批次链。发货后锁定原支出，退货或到账会撤销合购分配。请回原渠道办理。'),
        button('刷新订单'),
        if (!busy && rows.isEmpty) const Text('暂无可关联支出'),
        for (final r in rows)
          TextButton(
            onPressed: busy ? null : () => setState(() => pick(r)),
            child: Text(
              '${chosen == r ? "当前" : "选择"}订单 ${purchaseCode(r.id)} · ${r.date} · ${r.book}/${r.account} · ${r.fields.first} · ${money(r.cents)} 元',
            ),
          ),
        if (order != null) ...[
          Text(
            '原付 ${money(order.cents)} 元 · 已返 ${money(h.returnedCents)} 元 · 净付 ${money(left)} 元',
          ),
          const Text('仅记录实际到账，不改账本余额。退换必填原因，复购与追评请填对应批次和评价。'),
          for (final e in h.events)
            Text(
              '${e.date} · ${h.describe(e)}${e.cents > 0 ? " · ${money(e.cents)} 元" : ""}',
            ),
          for (var i = 0; i < labels.length; i++)
            TextField(
              controller: inputs[i],
              enabled: !busy,
              decoration: InputDecoration(labelText: labels[i]),
            ),
          Wrap(
            children: [
              if (h.events.isEmpty)
                button('发货')
              else ...[
                ...[
                  if (!h.sentBack) ...[
                    button(h.accepted ? '换新' : '验收'),
                    if (left > 0) button('价保'),
                    button('退货'),
                  ],
                  if (left > 0) button('退款'),
                ],
                button('追评'),
                button('复购'),
              ],
            ],
          ),
        ],
        if (message.isNotEmpty) Text(message),
      ],
    );
  }
}
