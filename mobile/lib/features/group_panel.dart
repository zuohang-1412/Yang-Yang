part of 'shopping.dart';

class _GroupPanel extends StatefulWidget {
  const _GroupPanel(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_GroupPanel> createState() => _GroupPanelState();
}

class _GroupPanelState extends State<_GroupPanel> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const labels = ['对方秧秧 ID', '总片数', '我家片数', '收到的分配码'];
  final inputs = List.generate(labels.length, (_) => TextEditingController());
  String message = '';
  List<Posting> rows = [];
  Posting? chosen;
  bool busy = false, locked = false;
  GroupPurchase? preview;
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
      preview = null;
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

  Future<void> run([String action = '刷新实付']) async {
    if (!active || busy) return;
    final repo = widget.repo,
        owner = widget.owner,
        peer = inputs.first.text.trim(),
        row = chosen;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (action == '刷新实付') {
        final book = await repo.ledger(owner);
        if (!active) return;
        rows = book.purchaseExpenses.toList().reversed.toList();
        chosen = null;
        preview = null;
      } else if (action == '查看分配') {
        final raw = await repo.groupPurchase(
          owner,
          peer,
          inputs.last.text.trim(),
        );
        if (!active) return;
        message = raw == null
            ? '暂无有效分配'
            : '已分配 · 我家待还\n${GroupPurchase.read(raw).summary}';
      } else if (row != null) {
        final code = purchaseCode(row.id);
        if (action == '撤销此单分配') {
          await repo.groupPurchase(owner, '', code, revoke: true);
          message = '已撤销，原实付保留';
          preview = null;
        } else if (action == '预览份额') {
          int quantity(int i) {
            final s = inputs[i].text.trim();
            if (!RegExp(r'^[1-9][0-9]{0,5}$').hasMatch(s)) {
              throw const FormatException();
            }
            return int.parse(s);
          }

          preview = GroupPurchase(row.cents, quantity(1), quantity(2));
        } else {
          await repo.groupPurchase(owner, peer, code, publish: preview!);
          message = '已分配 · 将分配码 $code 告知对方';
        }
      }
    } on FormatException {
      message = '请核对分配码或片数，两家都须取正整数片';
    } catch (_) {
      message = '操作未确认，请核对关系和原单后重试。修改已有分配前请先撤销。';
    } finally {
      if (active) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(String text) =>
      TextButton(onPressed: busy ? null : () => run(text), child: Text(text));
  @override
  Widget build(BuildContext context) {
    if (!active) return const Text('请重新进入核对身份');
    return Column(
      children: [
        const Text('仅限本机换号。双方须已有家庭关系，并各自另管理一个独立家庭。仅共享本次实付和片数，不扣款、不新增支出。'),
        for (final i in [0, 3, 1, 2]) ...[
          TextField(
            controller: inputs[i],
            enabled: !busy,
            decoration: InputDecoration(labelText: labels[i]),
            onChanged: (_) => setState(() {
              message = '';
              preview = null;
            }),
          ),
          if (i == 3) ...[
            button('查看分配'),
            const Text('我已付款 · 请先在账本记一次支出，再选原单。半分归实付方。改删原单或转作其他分配会撤销共享。'),
            button('刷新实付'),
            for (final r in rows)
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        chosen = r;
                        preview = null;
                        message = '';
                      }),
                child: Text(
                  '${chosen == r ? "已选" : "选择"} ${GroupPurchase.money(r.cents)} 元 · ${r.date} · ${r.book} / ${r.account} · ${purchaseCode(r.id)}',
                ),
              ),
          ],
        ],
        if (chosen != null) ...[
          button('预览份额'),
          if (preview != null) ...[
            Text('给 ${inputs.first.text.trim()} 核对\n${preview!.summary}'),
            button('确认分配'),
          ],
          button('撤销此单分配'),
        ],
        if (message.isNotEmpty) Text(message),
      ],
    );
  }
}
