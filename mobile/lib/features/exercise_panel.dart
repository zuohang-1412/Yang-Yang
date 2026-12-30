part of 'shopping.dart';

class _ExercisePanel extends StatefulWidget {
  const _ExercisePanel(this.repo, this.owner, this.verify);
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<_ExercisePanel> createState() => _ExerciseState();
}

class _ExerciseState extends State<_ExercisePanel> with WidgetsBindingObserver {
  Future<void> share({bool send = false, bool revoke = false}) async {
    if (busy) return;
    final stamp = ++epoch;
    setState(() {
      busy = true;
      received = message = '';
    });
    try {
      final name = await widget.repo.trainingInvite(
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
            ? '暂无共享训练'
            : '已共享所选时段';
      }
    } on FormatException {
      message = "请填写有效的训练起止时间，最长 24 小时。";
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
  String goal = '力量训练', received = '', message = '';
  int epoch = 0;
  bool busy = false, ready = false;
  Map<String, dynamic> data = {};
  Map<String, dynamic>? retry;
  bool reviewing = false;
  Timer? ticker;
  int get now => DateTime.now().millisecondsSinceEpoch;
  ExerciseClock get clock => ExerciseClock(data['saved'] ?? 0, data['start']);
  List get sets => data['sets'] ?? [];
  List get history => data['history'] ?? [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (clock.start != null) setState(() {});
    });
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
    ticker?.cancel();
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
      final result = await exercise(
        widget.owner,
        goal,
        widget.verify,
        next: next,
      );
      if (!mounted) return;
      final priorCount = history.length;
      final priorSets = sets.length;
      final priorSource = data['source'];
      data = result;
      ready = true;
      retry = null;
      if (next == null || priorSource != data['source']) {
        fields[0].text = data['source'] ?? '';
      }
      if (next == null || history.length != priorCount) {
        for (final i in [1, 2, 5, 6]) {
          fields[i].clear();
        }
      }
      if (sets.length != priorSets) fields[1].clear();
      if (next != null) message = '已保存';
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

  void save(bool finish) {
    if (busy || data['finished'] == true) return;
    final count = value(1);
    final steps = value(5);
    final pulse = value(6);
    bool valid(String v, int digits) =>
        RegExp('^[0-9]{1,$digits}\$').hasMatch(v);
    if (!finish) {
      if (!valid(count, 4) || int.parse(count) == 0) {
        setState(() => message = '请填写正整数次数，最多四位');
        return;
      }
      load({
        'sets': [...sets, int.parse(count)],
      });
      return;
    }
    if ((steps.isNotEmpty && !valid(steps, 6)) ||
        (pulse.isNotEmpty && (!valid(pulse, 3) || int.parse(pulse) == 0)) ||
        value(2).length > 120 ||
        count.isNotEmpty) {
      setState(() => message = '请先记组或清空次数，检查步数、心率和路线长度');
      return;
    }
    final end = now;
    load({
      'finished': true,
      'firstAt': null,
      'start': null,
      'saved': 0,
      'sets': null,
      'history': [
        ...history,
        {
          'at': DateTime.fromMillisecondsSinceEpoch(end)
              .toString()
              .substring(0, 16),
          'endedAt': end,
          'firstAt':
              data['firstAt'] ??
              (clock.start == null && clock.saved == 0 ? end : null),
          'source': data['source'],
          'sets': sets,
          'seconds': clock.elapsed(end) ~/ 1000,
          'route': value(2),
          'steps': int.tryParse(steps),
          'pulse': pulse,
        },
      ],
    });
  }

  Widget button(String title, VoidCallback action) => TextButton(
    onPressed: busy || retry != null ? null : action,
    child: Text(title),
  );
  Widget input(String title, TextEditingController field) => TextField(
    controller: field,
    enabled: !busy && retry == null,
    decoration: InputDecoration(labelText: title),
    onChanged: (_) => setState(() {
      received = message = '';
    }),
  );
  @override
  Widget build(BuildContext context) {
    final seconds = clock.elapsed(now) ~/ 1000;
    final phase = seconds % 90;
    final total = history.fold<int>(
      0,
      (sum, r) => sum + (r['steps'] as int? ?? 0),
    );
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          button(
            reviewing ? '收起回顾' : '个人运动回顾',
            () => setState(() => reviewing = !reviewing),
          ),
          if (reviewing)
            _ReviewPanel(
              widget,
              key: ValueKey((widget.owner, history.length, goal)),
            ),
          const Text('仅本人本机 · 切换目标会清空未保存输入'),
          Wrap(
            children: [
              for (final g in ['力量训练', '耐力训练', '柔韧训练'])
                button(g, () {
                  if (g == goal) return;
                  for (final field in [...fields, peer]) {
                    field.clear();
                  }
                  goal = g;
                  ready = false;
                  data = {};
                  received = '';
                  load();
                }),
            ],
          ),
          if (message.isNotEmpty) Text(message),
          if (retry != null || !ready)
            TextButton(
              onPressed: busy ? null : () => load(),
              child: const Text('重试原操作'),
            ),
          if (ready) ...[
            Text('目标 · $goal'),
            Text(data['source'] == null ? '未选课程' : "当前课程 · ${data['source']}"),
            input('课程来源', fields[0]),
            button('保存课程', () {
              if (value(0).isEmpty ||
                  value(0).length > 120 ||
                  sets.isNotEmpty ||
                  clock.start != null ||
                  clock.saved != 0) {
                setState(() => message = '来源限 1–120 字，训练中请先打卡');
                return;
              }
              load({'source': value(0)});
            }),
            if (data['finished'] == true)
              button('开始下一次', () => load({'finished': false}))
            else if (data['source'] != null) ...[
              const Text('每轮练习 60 秒，休息 30 秒 · 后台继续计时'),
              Text(
                "第 ${seconds ~/ 90 + 1} 轮 · ${phase < 60 ? '练习' : '休息'}剩余 ${phase < 60 ? 60 - phase : 90 - phase} 秒 · 累计 $seconds 秒",
              ),
              button(
                clock.start != null
                    ? '暂停计时'
                    : clock.saved == 0
                    ? '开始计时'
                    : '继续计时',
                () {
                  final stamp = now;
                  final c = clock.toggle(stamp);
                  load({
                    'saved': c.saved,
                    'start': c.start,
                    if (clock.start == null &&
                        clock.saved == 0 &&
                        data['firstAt'] == null)
                      'firstAt': stamp,
                  });
                },
              ),
              Text("已记 ${sets.length} 组 · ${sets.join('、')}"),
              input('本组次数', fields[1]),
              button('记一组', () => save(false)),
              const Text('以下可选手填，仅自己可见。路线最多 120 字，步数最多六位，心率为每分钟次数。'),
              input('路线', fields[2]),
              input('步数', fields[5]),
              input('心率', fields[6]),
              button('完成打卡', () => save(true)),
            ],
            Text('打卡 ${history.length} 次 · 共 $total 步'),
            for (final r in history.reversed)
              Text(
                "${r['at']} · ${r['source']} · ${r['seconds']} 秒\n每组次数 ${r['sets'].join('、')} · ${r['route']} · ${r['steps'] ?? '—'} 步 · ${r['pulse'] == '' ? '—' : r['pulse']} 次/分",
              ),
            const Divider(),
            const Text('同一安装的家人只收到所填时段，再发替换。格式 YYYY-MM-DD HH:mm'),
            input('陪练秧秧 ID', peer),
            input('训练开始', fields[3]),
            input('训练结束', fields[4]),
            Wrap(
              children: [
                button('仅邀请此时段', () => share(send: true)),
                button('撤销训练', () => share(revoke: true)),
                button('查看家人训练', () => share()),
              ],
            ),
            if (received.isNotEmpty) Text('家人训练 · $received'),
          ],
        ],
      ),
    );
  }
}
