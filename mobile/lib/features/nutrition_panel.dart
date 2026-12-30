part of 'shopping.dart';

class _NutritionPanel extends StatefulWidget {
  const _NutritionPanel(this.repo, this.owner, this.verify);
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_NutritionPanel> createState() => _NutritionState();
}

class _NutritionState extends State<_NutritionPanel>
    with WidgetsBindingObserver {
  final fields = [for (final _ in nutritionLabels) TextEditingController()];
  final peer = TextEditingController();
  List<List<String>> rows = [];
  String? draft;
  String kind = '估算', message = '', received = '';
  bool busy = false, pending = false;
  int epoch = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      epoch++;
      setState(() {
        received = '';
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final f in [...fields, peer]) {
      f.dispose();
    }
    super.dispose();
  }

  void edit([List<String>? from]) {
    epoch++;
    received = '';
    draft = const Uuid().v4();
    for (var i = 0; i < fields.length; i++) {
      fields[i].text = from?[i] ?? '';
    }
    kind = '估算';
    message = '';
  }

  Future<void> load({bool submit = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final items = await nutrition(
        widget.owner,
        widget.verify,
        id: submit ? draft : null,
        values: submit ? [for (final f in fields) f.text.trim(), kind] : null,
      );
      if (!mounted) return;
      rows = items;
      if (submit) {
        draft = null;
        pending = false;
        message = '已计入本人日记';
      }
    } on FormatException {
      message = '请填全必填项，份量须为正，饮水和能量可为 0，最多三位小数。';
    } catch (_) {
      pending = submit;
      message = submit ? '结果待核对，请按原内容重试。' : '读取失败，请重新打开。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> share({String? dish, bool revoke = false}) async {
    if (busy) return;
    final stamp = ++epoch;
    setState(() {
      busy = true;
      received = message = '';
    });
    try {
      final name = await widget.repo.sharedDish(
        widget.owner,
        peer.text.trim(),
        publish: dish,
        revoke: revoke,
      );
      if (!mounted || stamp != epoch) return;
      if (name != null) {
        received = name;
      } else {
        message = revoke
            ? '已撤销共享'
            : dish == null
            ? '暂无共享菜名'
            : '已共享菜名「$dish」';
      }
    } catch (_) {
      if (stamp == epoch) message = '无法核实共享状态，请联网核对家庭成员 ID。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('本机个人记录 · 菜单和照片不计入摄入。数值按本次来源标记，不提供医疗建议。'),
        Text('已确认 ${rows.length} 餐'),
        if (message.isNotEmpty) Text(message),
        if (busy) const LinearProgressIndicator(),
        if (draft == null) ...[
          Wrap(
            children: [
              TextButton(
                onPressed: busy ? null : () => setState(() => edit()),
                child: const Text('记录本次饮食'),
              ),
              if (rows.isNotEmpty)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => edit(rows.first)),
                  child: const Text('复制上次饮食'),
                ),
            ],
          ),
          TextField(
            controller: peer,
            enabled: !busy,
            onChanged: (_) => setState(() {
              received = message = '';
            }),
            decoration: const InputDecoration(labelText: '家庭成员秧秧 ID'),
          ),
          const Text('仅限本机换号查看。共享会替换发给此人的上一道菜名，请勿在菜名中填写隐私。'),
          Wrap(
            children: [
              if (rows.isNotEmpty)
                TextButton(
                  onPressed: busy ? null : () => share(dish: rows.first.first),
                  child: Text('仅共享「${rows.first.first}」'),
                ),
              TextButton(
                onPressed: busy ? null : () => share(revoke: true),
                child: const Text('撤销共享'),
              ),
              TextButton(
                onPressed: busy ? null : () => share(),
                child: const Text('查看对方共享菜名'),
              ),
            ],
          ),
          if (received.isNotEmpty) Text('家人共享 · $received'),
        ] else ...[
          if (!pending) const Text('本人草稿 · 未计入摄入，关闭即丢弃。请核对本次实际用量和来源。'),
          for (var i = 0; i < fields.length; i++)
            TextField(
              controller: fields[i],
              enabled: !busy && !pending,
              decoration: InputDecoration(labelText: nutritionLabels[i]),
            ),
          const Text('本次数据依据（混合来源请选估算）'),
          Wrap(
            children: [
              for (final k in ['估算', '实测'])
                ChoiceChip(
                  label: Text(k),
                  selected: kind == k,
                  onSelected: busy || pending
                      ? null
                      : (_) => setState(() {
                          kind = k;
                        }),
                ),
            ],
          ),
          Wrap(
            children: [
              FilledButton(
                onPressed: busy ? null : () => load(submit: true),
                child: const Text('确认本次摄入'),
              ),
              if (!pending)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() {
                          draft = null;
                          message = '';
                        }),
                  child: const Text('取消草稿'),
                ),
            ],
          ),
        ],
        for (final r in rows)
          ListTile(
            title: Text('${r[0]} · ${r[1]} 克 · ${r[6]}'),
            subtitle: Text(
              '${r[7].substring(0, 16).replaceFirst("T", " ")} · 饮水 ${r[2]} 毫升\n${r[3]} · 来源 ${r[4]} · ${r[5].isEmpty ? "能量未知" : "${r[5]} 千卡"}',
            ),
          ),
      ],
    ),
  );
}
