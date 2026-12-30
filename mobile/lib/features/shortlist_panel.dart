part of 'shopping.dart';

class _Shortlist extends StatefulWidget {
  const _Shortlist(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Shortlist> createState() => _ShortlistState();
}

class _ShortlistState extends State<_Shortlist> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final signals = Listenable.merge([
    IdentityRepository.sessionRevision,
    IdentityRepository.receiptScope,
  ]);
  static const labels = [
    '来源内容',
    '品名',
    '型号',
    '尺码',
    '每包件数',
    '整包价',
    '提醒价',
    '新整包价',
    '家人 ID',
  ];
  final inputs = List.generate(labels.length, (_) => TextEditingController());
  String kind = Offer.sources.first, message = '';
  List<Offer> rows = [];
  String? raw;
  Offer? chosen;
  bool busy = false, locked = false, ready = false, confirm = false;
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

  Future<void> run([String action = '读取']) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      message = '';
      confirm = false;
    });
    final repo = widget.repo,
        owner = widget.owner,
        peer = inputs.last.text.trim();
    final item = chosen;
    try {
      if (action == '读取') {
        raw = await repo.readShortlist(owner, revision);
        if (!active) return;
        rows = [for (final row in jsonDecode(raw ?? '[]')) Offer.restore(row)];
        chosen = null;
        ready = true;
        return;
      }
      if (['确认分享', '撤销分享', '查看家人候选'].contains(action)) {
        final received = await repo.sharedOffer(
          owner,
          peer,
          offer: action == '确认分享' ? item : null,
          revoke: action == '撤销分享',
        );
        if (active) {
          message = switch (action) {
            '确认分享' => '已共享规格与报价',
            '撤销分享' => '已撤销分享',
            _ => received == null ? '暂无共享候选' : '家人 $peer · $received',
          };
        }
        return;
      }
      final next = [...rows];
      Offer? updated;
      String result = action;
      if (action == '保存候选') {
        updated = Offer.parse([kind, ...inputs.take(7).map((c) => c.text)]);
        if (next.any(
          (e) =>
              e.spec == updated!.spec &&
              e.note == updated.note &&
              e.kind == updated.kind,
        )) {
          message = '该来源和规格已存在，请选择后更新报价';
          return;
        }
        next.add(updated);
        result = '已保存候选';
      } else {
        final index = next.indexOf(item!);
        if (action == '移除候选') {
          next.removeAt(index);
        } else {
          updated = action == '更新报价'
              ? item.quote(inputs[7].text)
              : item.mark(ack: action == '确认提醒');
          next[index] = updated;
          result = action == '确认提醒'
              ? '已确认提醒'
              : action == '更新报价'
              ? (updated.alert ? '已记录新报价' : '报价已核对')
              : (updated.repeat ? '已保留复购规格' : '已取消复购');
        }
      }
      final encoded = jsonEncode(next.map((e) => e.data).toList());
      await repo.writeShortlist(owner, revision, encoded, expected: raw);
      if (!active) return;
      raw = encoded;
      rows = next;
      chosen = updated;
      message = result;
      if (action == '保存候选') {
        for (final c in inputs.take(8)) {
          c.clear();
        }
      }
    } on FormatException {
      message = '请核对来源、品名、型号、尺码、1–9999 件及正数金额（最多两位小数）';
    } catch (_) {
      message = '操作未确认，请核对账号、家庭权限或刷新重试';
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
    if (!active) return const Text('请收起后重新打开清单');
    final item = chosen;
    Widget field(int i) => TextField(
      controller: inputs[i],
      enabled: !busy,
      decoration: InputDecoration(labelText: labels[i]),
      onChanged: (_) {
        if (confirm || message.isNotEmpty) {
          setState(() {
            confirm = false;
            message = '';
          });
        }
      },
    );
    Widget button(String name, [VoidCallback? fn]) => TextButton(
      onPressed: busy ? null : fn ?? () => run(name),
      child: Text(name),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('本人本机 · 手填人民币整包价，仅在更新时从高于提醒价降至该价或以下提示一次。留空不提醒。'),
        button('刷新清单', () => run()),
        if (ready) ...[
          Wrap(
            children: [
              for (final source in Offer.sources)
                ChoiceChip(
                  label: Text(source),
                  selected: kind == source,
                  onSelected: busy
                      ? null
                      : (_) => setState(() {
                          if (kind != source) inputs.first.clear();
                          kind = source;
                          message = '';
                          confirm = false;
                        }),
                ),
            ],
          ),
          Text(kind == '商品链接' ? '粘贴 HTTPS 链接，不自动访问' : '手填$kind摘录，不读取原图或私人记录'),
          for (var i = 0; i < 7; i++) field(i),
          button('保存候选'),
          if (rows.isEmpty) const Text('暂无候选'),
          for (final e in rows)
            Card(
              child: ListTile(
                selected: e == item,
                title: Text('${e.repeat ? "复购 · " : ""}${e.summary}'),
                subtitle: Text(
                  '${e.pending == null ? "" : "降价已达标 · ${moneyText(e.pending!)} 元（待确认）\n"}${e.kind} · ${e.note}\n${e.target == null ? "未设提醒" : "提醒价 ${moneyText(e.target!)} 元"}',
                ),
                trailing: button(
                  '选择 ${e.size}',
                  () => setState(() {
                    chosen = e;
                    inputs[7].clear();
                    message = '';
                    confirm = false;
                  }),
                ),
              ),
            ),
          if (item != null) ...[
            Text('当前 · ${item.summary}'),
            field(7),
            Wrap(
              children: [
                button('更新报价'),
                if (item.pending != null) button('确认提醒'),
                button(item.repeat ? '取消复购' : '保留复购'),
                button(
                  '外部下单',
                  () => setState(() {
                    confirm = false;
                    message = '请自行前往原渠道核对规格并下单，秧秧不下单、不付款。长按复制规格或链接。';
                  }),
                ),
                button(
                  '移除候选',
                  () => setState(() {
                    message = '确认移除所选候选及复购标记？';
                    confirm = false;
                  }),
                ),
              ],
            ),
            if (message.startsWith('确认移除')) button('确认移除', () => run('移除候选')),
          ],
          const Text('同一安装内按家人 ID 分享一份快照，再次分享覆盖旧内容。移除本人候选不会撤销分享。'),
          field(8),
          Wrap(
            children: [
              if (item != null)
                button(
                  '分享所选',
                  () => setState(() {
                    confirm = true;
                    message =
                        '仅向 ${inputs.last.text.trim()} 分享\n${item.summary}';
                  }),
                ),
              button('查看家人候选'),
              button('撤销分享'),
            ],
          ),
        ],
        if (message.isNotEmpty) Text(message),
        if (item != null && message.startsWith('请自行前往原渠道')) ...[
          SelectableText(item.summary),
          if (item.kind == Offer.sources.first) SelectableText(item.note),
        ],
        if (confirm)
          Wrap(
            children: [
              button('确认分享'),
              button(
                '取消分享',
                () => setState(() {
                  message = '';
                  confirm = false;
                }),
              ),
            ],
          ),
      ],
    );
  }
}
