part of 'shopping.dart';

class _FormulaLabels extends StatefulWidget {
  const _FormulaLabels(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_FormulaLabels> createState() => _FormulaLabelsState();
}

class _FormulaLabelsState extends State<_FormulaLabels>
    with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const labels = [
    '品牌',
    '销售地区',
    '产品标签原文',
    '标签版本',
    '适用阶段原文',
    '原始出处（包装位置或原文链接）',
    '资料冲突（无则留空）',
  ];
  final inputs = List.generate(labels.length, (_) => TextEditingController());
  String message = '';
  List<FormulaLabel> rows = [];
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
    if (index != null &&
        inputs.indexed.any(
          (e) =>
              e.$2.text != (chosen == null ? '' : rows[chosen!].values[e.$1]),
        )) {
      setState(() => message = '请先保存或放弃当前输入，再切换信息卡');
      return;
    }
    setState(() {
      chosen = index;
      message = '';
      for (final (i, c) in inputs.indexed) {
        c.text = index == null ? '' : rows[index].values[i];
      }
    });
  }

  Future<void> run([int? confirmIndex]) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!ready) {
        final stored = await widget.repo.readFormulaLabels(
          widget.owner,
          revision,
        );
        if (!active) return;
        rows = [
          for (final r in jsonDecode(stored ?? '[]') as List)
            FormulaLabel.decode(r),
        ];
        raw = stored;
        ready = true;
      } else {
        final fields = inputs.map((c) => c.text).toList();
        final next = FormulaLabel.update(
          rows,
          confirmIndex != null
              ? rows[confirmIndex].confirm()
              : chosen == null
              ? FormulaLabel(fields)
              : rows[chosen!].edit(fields),
          confirmIndex ?? chosen,
        );
        final encoded = jsonEncode(next.map((r) => r.encode()).toList());
        await widget.repo.writeFormulaLabels(
          widget.owner,
          revision,
          encoded,
          expected: raw,
        );
        if (!active) return;
        rows = next;
        raw = encoded;
        if (confirmIndex == null) edit(null);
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
                TextButton(onPressed: run, child: const Text('重新读取信息卡')),
              ],
            );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '仅本人本机可见。请逐项对照当地包装或发布方原文。缺项或有冲突可存草稿。本人核对不代表官方认证，不记录实际使用，不提供换奶建议。不同版本请另建卡，编辑保存后需重新核对。',
        ),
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
              child: Text(chosen == null ? '保存信息卡' : '更新信息卡'),
            ),
            TextButton(
              onPressed: busy ? null : () => edit(null),
              child: Text(chosen == null ? '放弃输入' : '取消编辑'),
            ),
          ],
        ),
        if (message.isNotEmpty) Text(message),
        for (final (i, row) in rows.indexed)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(row.status),
                  for (final (j, label) in labels.indexed)
                    if (j != 6 || row.values[j].isNotEmpty)
                      Text(
                        '$label · ${row.values[j].isEmpty ? "待补" : row.values[j]}',
                      ),
                  TextButton(
                    onPressed: busy ? null : () => edit(i),
                    child: Text('编辑 ${row.title}'),
                  ),
                  if (row.complete && !row.checked && chosen == null)
                    OutlinedButton(
                      onPressed: busy ? null : () => run(i),
                      child: const Text('我已逐项核对原始出处'),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
