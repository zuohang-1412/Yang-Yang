part of 'shopping.dart';

class _CarePanel extends StatefulWidget {
  const _CarePanel(this.repo, this.owner, this.verify);
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_CarePanel> createState() => _CareState();
}

class _CareState extends State<_CarePanel> with WidgetsBindingObserver {
  final basket = <(String, String), int>{};
  Future<void> share({bool send = false, bool revoke = false}) async {
    if (busy) return;
    final stamp = ++epoch;
    setState(() {
      busy = true;
      received = message = '';
    });
    try {
      final name = await widget.repo.sharedCareOrder(
        widget.owner,
        peer.text.trim(),
        items: send
            ? [for (final e in basket.entries) (e.key.$1, e.key.$2, e.value)]
            : null,
        revoke: revoke,
      );
      if (!mounted || stamp != epoch) return;
      if (name != null) {
        received = readCareOrder(name);
      } else {
        message = revoke
            ? '已撤销共享'
            : !send
            ? '暂无共享代买'
            : '已共享代买清单';
      }
    } on FormatException {
      message = "代买信息无效";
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

  String value(int i) => fields[i].text.trim();
  final fields = List.generate(7, (_) => TextEditingController());
  final peer = TextEditingController();
  String received = '', message = '';
  int epoch = 0;
  bool busy = false, ready = false;
  Map<String, dynamic> data = {};
  Map<String, dynamic>? retry;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    epoch++;
    setState(() {
      received = '';
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final f in [...fields, peer]) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> load([Map<String, dynamic>? patch]) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    final next = patch == null
        ? retry
        : {...data, ...patch, 'revision': (data['revision'] ?? 0) + 1};
    try {
      final result = await careJournal(
        widget.owner,
        'personal',
        widget.verify,
        next: next,
      );
      if (!mounted) return;

      data = result;
      ready = true;
      retry = null;
      if (next != null) {
        for (final field in fields) {
          field.clear();
        }
        editing = null;
        message = '已保存';
      }
    } catch (_) {
      retry = next;
      message = '请重试原操作';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(String title, VoidCallback action) => TextButton(
    onPressed: busy || retry != null ? null : action,
    child: Text(title),
  );
  Widget input(String title, TextEditingController field) => TextField(
    controller: field,
    enabled:
        !busy &&
        retry == null &&
        (editing == null || (field != fields[0] && field != fields[1])),
    decoration: InputDecoration(labelText: title),
    onChanged: (_) => setState(() {
      received = message = '';
    }),
  );
  static const labels = ['商品名', '商品版本', '标签成分', '个人偏好', '使用感受', '肤质', '敏感备注'];
  static const keys = [
    'product',
    'version',
    'label',
    'preference',
    'feeling',
    'skin',
    'note',
  ];
  List<Map> get rows => (data['rows'] as List? ?? []).cast<Map>();
  int? editing;
  void save() {
    try {
      careOrder([(value(0), value(1), 1)]);
    } on FormatException {
      setState(
        () => message = '品名和版本各限 30 字，以汉字或字母数字开头，可含空格、括号、加号、数字前的小数点和短横线',
      );
      return;
    }
    if (value(2).replaceAll(RegExp(r'[,，、;；\s]'), '').isEmpty ||
        fields.any((f) => f.text.length > 1200)) {
      setState(() => message = '请填写标签成分，每项输入限 1200 字');
      return;
    }
    final row = {for (int i = 0; i < keys.length; i++) keys[i]: value(i)};
    final updated = [...rows];
    final index = updated.indexWhere(
      (r) => r['product'] == row['product'] && r['version'] == row['version'],
    );
    if ((editing ?? -1) != index) {
      setState(() => message = '此版本已存在，请选择对应版本编辑');
      return;
    }
    if (index < 0) {
      updated.add(row);
    } else {
      updated[index] = {...updated[index], ...row};
    }
    load({'rows': updated});
  }

  @override
  Widget build(BuildContext context) {
    final entries = rows;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          const Text('本人本机 · 按录入顺序与同名商品上一版比较。成分用顿号分隔，修改已存版本请点编辑。'),
          if (ready) ...[
            for (int i = 0; i < labels.length; i++) input(labels[i], fields[i]),
            button('保存配方', save),
            if (editing != null)
              button(
                '取消编辑',
                () => setState(() {
                  editing = null;
                  for (final field in fields) {
                    field.clear();
                  }
                  message = '';
                }),
              ),
          ],
          if (message.isNotEmpty) Text(message),
          if (retry != null || !ready)
            TextButton(
              onPressed: busy ? null : () => load(),
              child: const Text('重试原操作'),
            ),
          if (ready) ...[
            const Divider(),
            const Text(
              '点下方代买按钮每次加一件，最多 20 款各 99 件，仅分享品名、版本和数量。请勿在品名和版本中填写隐私。同一安装内再次发送会替换上次清单，不授予付款权限。',
            ),
            input('代买人秧秧 ID', peer),
            Wrap(
              children: [
                for (final e in basket.entries)
                  button(
                    '减一 · ${e.key.$1} · ${e.key.$2} × ${e.value}',
                    () => setState(() {
                      if (e.value == 1) {
                        basket.remove(e.key);
                      } else {
                        basket[e.key] = e.value - 1;
                      }
                      message = '';
                    }),
                  ),
                if (basket.isNotEmpty)
                  button('分享代买清单', () => share(send: true)),
                button('撤销代买清单', () => share(revoke: true)),
                button('查看家人代买', () => share()),
              ],
            ),
            if (received.isNotEmpty) Text('家人代买 · $received'),
            if (entries.isEmpty) const Text('暂无配方'),
            for (int i = entries.length - 1; i >= 0; i--) ...[
              const Divider(),
              Text("${entries[i]['product']} · ${entries[i]['version']}"),
              for (int j = 2; j < keys.length; j++)
                if (entries[i][keys[j]] != '')
                  Text('${labels[j]} · ${entries[i][keys[j]]}'),
              if (entries
                      .take(i)
                      .where((r) => r['product'] == entries[i]['product'])
                      .lastOrNull
                  case final prior?)
                Text("对比 ${prior['version']} · ${careDiff(prior, entries[i])}"),
              Wrap(
                children: [
                  button(
                    "编辑 ${entries[i]['product']} · ${entries[i]['version']}",
                    () {
                      editing = i;
                      for (int j = 0; j < keys.length; j++) {
                        fields[j].text = entries[i][keys[j]];
                      }
                      setState(() => message = '已填入上方表单');
                    },
                  ),
                  button(
                    "代买 ${entries[i]['product']} · ${entries[i]['version']}",
                    () => setState(() {
                      final id = (
                        entries[i]['product'] as String,
                        entries[i]['version'] as String,
                      );
                      final count = basket[id] ?? 0;
                      if (count == 99 || (count == 0 && basket.length == 20)) {
                        message = '已到清单上限';
                        return;
                      }
                      basket[id] = count + 1;
                      message = '已加入清单，尚未发送';
                    }),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}
