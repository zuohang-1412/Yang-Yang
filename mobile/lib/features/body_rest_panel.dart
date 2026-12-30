part of 'shopping.dart';

class _BodyRestPanel extends StatefulWidget {
  const _BodyRestPanel(this.repo, this.owner, this.verify);
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_BodyRestPanel> createState() => _BodyRestState();
}

class _BodyRestState extends State<_BodyRestPanel> with WidgetsBindingObserver {
  final fields = [
    for (final _ in [0, 1, 2, 3, 4]) TextEditingController(),
  ];
  final peer = TextEditingController();
  List<List<String>> rows = [];
  String? draft;
  String subject = '本人',
      unit = '千克',
      display = '千克',
      message = '',
      received = '';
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

  Future<void> load({bool submit = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final items = await bodyRest(
        widget.owner,
        widget.verify,
        id: submit ? draft : null,
        values: submit
            ? [
                subject,
                value(0),
                value(1),
                if (!sleep) ...[unit, value(2)],
              ]
            : null,
      );
      if (!mounted) return;
      rows = items;
      if (submit) {
        draft = null;
        pending = false;
        message = '已保存本次记录';
      }
    } on FormatException {
      message = '请核对实测时间和来源。体重须为正，最多三位小数，睡眠结束须晚于开始且不超过 24 小时。';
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

  Future<void> share({bool send = false, bool revoke = false}) async {
    if (busy) return;
    final stamp = ++epoch;
    setState(() {
      busy = true;
      received = message = '';
    });
    try {
      final name = await widget.repo.sharedFreeTime(
        widget.owner,
        peer.text.trim(),
        slot: send ? (value(3), value(4)) : null,
        revoke: revoke,
      );
      if (!mounted || stamp != epoch) return;
      if (name != null) {
        received = name;
      } else {
        message = revoke
            ? '已撤销共享'
            : !send
            ? '暂无共享空闲'
            : '已共享所选时段';
      }
    } on FormatException {
      message = "请填写有效的空闲起止时间，最长 24 小时。";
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

  bool sleep = false;
  String value(int i) => fields[i].text.trim();
  void clear() {
    epoch++;
    received = message = '';
    draft = null;
    for (final f in fields) {
      f.clear();
    }
    unit = display = '千克';
  }

  Widget button(String text, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text(text));
  Widget input(String label, TextEditingController controller) => TextField(
    controller: controller,
    enabled: !busy && !pending,
    onChanged: (_) => setState(() {
      received = message = '';
    }),
    decoration: InputDecoration(labelText: label),
  );
  Widget choices(
    List<String> options,
    String selected,
    ValueChanged<String> choose,
  ) => Wrap(
    children: [
      for (final option in options)
        ChoiceChip(
          label: Text(option),
          selected: selected == option,
          onSelected: busy || pending
              ? null
              : (_) => setState(() => choose(option)),
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final own = rows.where((r) => r.first == subject);
    final weights = own.where((r) => r.length == 5).toList();
    final rests = own.where((r) => r.length == 3).toList();
    final days = restDays(rests);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          const Text(
            '本机私人记录 · 孩子编号仅作本地标记，不关联家庭档案。按录入地钟面时间统计，如 2025-01-02 08:30。',
          ),
          if (draft == null) ...[
            choices(bodySubjects, subject, (v) {
              clear();
              subject = v;
            }),
            Wrap(
              children: [
                for (final isRest in [false, true])
                  button(
                    isRest ? '记睡眠或小憩' : '记实测体重',
                    () => setState(() {
                      clear();
                      sleep = isRest;
                      draft = const Uuid().v4();
                    }),
                  ),
              ],
            ),
            Text('$subject · 实测趋势 ${weights.length} 点'),
            if (weights.isNotEmpty) ...[
              const Text('按实测时间逐笔列出，同分钟按登记顺序，切换显示单位不新增记录'),
              choices(weightUnits, display, (v) => display = v),
              for (final (i, r) in weights.indexed)
                Text(
                  '第${i + 1}点 · ${r[1]} · 原值 ${r[2]} ${r[3]} · ${r[4]}\n≈ ${convertWeight(r[2], r[3], display).toStringAsFixed(4)} $display',
                ),
            ],
            const Text('每日休息 · 夜间和小憩重叠只算一次'),
            for (final day in days.entries)
              Text('${day.key} 共 ${day.value} 分钟'),
            for (final r in rests) Text('${r[1]} 至 ${r[2]}'),
            const Divider(),
            const Text('同一安装内仅共享本人手填的一个空闲时段，再次发送会替换。'),
            input('家人秧秧 ID', peer),
            input('空闲开始', fields[3]),
            input('空闲结束', fields[4]),
            Wrap(
              children: [
                button('仅共享所填空闲', () => share(send: true)),
                button('撤销空闲', () => share(revoke: true)),
                button('查看家人空闲', () => share()),
              ],
            ),
            if (received.isNotEmpty) Text('家人空闲 · $received'),
          ] else ...[
            Text('记录对象 · $subject'),
            input(sleep ? '睡眠开始' : '实测时间', fields[0]),
            input(sleep ? '睡眠结束' : '实测体重', fields[1]),
            if (!sleep) ...[
              choices(weightUnits, unit, (v) => unit = v),
              input('称量来源', fields[2]),
            ],
            button('确认保存本次', () => load(submit: true)),
            if (!pending) button('取消本次', () => setState(clear)),
          ],
          if (message.isNotEmpty) Text(message),
        ],
      ),
    );
  }
}
