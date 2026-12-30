part of 'shopping.dart';

class _Strollers extends StatefulWidget {
  const _Strollers(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Strollers> createState() => _StrollersState();
}

class _StrollersState extends State<_Strollers> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const labels = [
    '品牌与型号',
    '规格',
    '出行方式',
    '折叠体验',
    '车重（kg）',
    '实际使用（分钟）',
    '候选来源',
    '利益关系',
    '本家实测感受',
    '持有天数',
  ];
  final inputs = List.generate(labels.length, (_) => TextEditingController());
  String message = '';
  List<Stroller> rows = [];
  String? raw;
  int? chosen;
  bool busy = false, locked = false, ready = false;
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
      raw = null;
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

  void edit(int? index) {
    setState(() {
      chosen = index;
      message = '';
      for (final (i, c) in inputs.indexed) {
        c.text = index == null ? '' : rows[index].values[i];
      }
    });
  }

  Future<void> run() async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!ready) {
        final stored = await widget.repo.readStrollers(widget.owner, revision);
        if (!active) return;
        rows = [
          for (final r in jsonDecode(stored ?? '[]') as List)
            Stroller(List<String>.from(r)),
        ];
        raw = stored;
        ready = true;
      } else {
        final next = Stroller.update(
          rows,
          Stroller(inputs.map((c) => c.text).toList()),
          chosen,
        );
        final encoded = jsonEncode(next.map((r) => r.values).toList());
        await widget.repo.writeStrollers(
          widget.owner,
          revision,
          encoded,
          expected: raw,
        );
        if (!active) return;
        rows = next;
        raw = encoded;
        edit(null);
        message = '已保存到本机';
      }
    } on FormatException catch (e) {
      if (active) message = ready ? e.message : '无法读取原记录';
    } catch (_) {
      if (active) message = ready ? '保存未确认，请原样重试。若已修改过其他记录，请重新打开' : '读取失败';
    } finally {
      if (active) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!active) return const Text('已锁定，请重新打开');
    if (!ready) {
      return busy
          ? const LinearProgressIndicator()
          : Column(
              children: [
                Text(message),
                TextButton(onPressed: run, child: const Text('重新读取评价')),
              ],
            );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('仅本人本机可见。来源和利益关系单独记录。出行、折叠与感受只填本家亲测，使用时间累计实际分钟，不含闲置。未知留空。'),
        for (final (i, label) in labels.indexed)
          TextField(
            enabled: !busy,
            controller: inputs[i],
            decoration: InputDecoration(labelText: label),
          ),
        Wrap(
          children: [
            FilledButton(
              onPressed: busy ? null : run,
              child: Text(chosen == null ? '保存评价' : '更新评价'),
            ),
            if (chosen != null)
              TextButton(
                onPressed: busy ? null : () => edit(null),
                child: const Text('取消编辑'),
              ),
          ],
        ),
        if (message.isNotEmpty) Text(message),
        if (rows.isNotEmpty) ...[
          const Divider(),
          const Text('按规格对比 · 左右滑动查看更多'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const FixedColumnWidth(134),
              border: TableBorder.all(color: Theme.of(context).dividerColor),
              children: [
                TableRow(
                  children: [
                    const Text('型号 · 规格'),
                    for (final (i, r) in rows.indexed)
                      TextButton(
                        onPressed: busy ? null : () => edit(i),
                        child: Text('编辑 ${r.title}'),
                      ),
                  ],
                ),
                for (final (i, label) in [
                  '出行方式',
                  '折叠体验',
                  '车重',
                  '实际使用时长',
                  '候选来源',
                  '利益关系',
                  '本家实测感受',
                  '持有天数',
                ].indexed)
                  TableRow(
                    children: [
                      for (final v in [
                        label,
                        for (final row in rows) row.comparison[i],
                      ])
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(v),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
