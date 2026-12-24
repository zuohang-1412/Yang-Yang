import 'routine.dart';
export 'routine.dart';
import 'plan.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_service.dart';
import 'identity/data/identity_repository.dart';

class TrainingDraft extends ConsumerStatefulWidget {
  const TrainingDraft(
    this.repo,
    this.owner,
    this.raw,
    this.revision, {
    super.key,
  });
  final IdentityRepository repo;
  final String owner;
  final String? raw;
  final int revision;
  @override
  ConsumerState<TrainingDraft> createState() => _TrainingDraftState();
}

class _TrainingDraftState extends ConsumerState<TrainingDraft>
    with WidgetsBindingObserver {
  final answers = <String, String>{};
  late final ChatConnection chat;
  Routine? routine;
  bool saving = false;
  String day = '';
  int start = 1080;
  DailyPlan? get old => decodePlans(widget.raw)[day];
  int get revision => widget.revision;
  void discard() {
    routine = null;
    message = '';
  }

  Future<void> adopt() async {
    final r = routine;
    if (!active || saving || r == null || r.issue != null) return;
    setState(() {
      saving = true;
      message = '';
    });
    try {
      if (day != planDay(DateTime.now())) throw StateError('草稿已过期，请重新生成');
      if (old?.training != null) throw StateError('今天已有实练登记，原计划已保留');
      final plan = DailyPlan(day, '组合训练', start, r.seconds ~/ 60, null, r);
      final description = old == null ? '新增当天计划' : '替换 ${old!.summary}';
      if (!await confirm(
            '采用到今天？',
            '$description\n$day · ${plan.summary}\n${r.summary}',
            '确认采用',
          ) ||
          !active ||
          routine != r) {
        return;
      }
      final saved = await widget.repo.dailyPlans(
        widget.owner,
        save: plan,
        original: old?.day,
        expected: widget.raw,
        draftRevision: revision,
      );
      if (mounted && active && ModalRoute.of(context)!.isCurrent) {
        Navigator.pop(context, saved);
      }
    } on FormatException {
      message = '训练不能跨日，请提前开始';
    } on StateError catch (e) {
      message = e.message;
    } catch (_) {
      message = '未能核实保存结果，请返回重新查看。';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void adjust(Routine r, int i, int seconds) {
    if (active && routine == r) {
      setState(() {
        routine = r.replace(i, r.steps[i].$1, work: seconds);
        message = '';
      });
    }
  }

  List<Widget> review(Routine r) => [
    Text(r.summary),
    const Text('可替换动作或调整秒数，间歇不变。仅在本机修改。'),
    for (final (i, step) in r.steps.indexed) ...[
      Wrap(
        spacing: 6,
        children: [
          Text('第${i + 1}项'),
          for (final name in r.request.allowed)
            ChoiceChip(
              label: Text(name),
              selected: name == step.$1,
              onSelected: saving
                  ? null
                  : (_) {
                      if (active && routine == r) {
                        setState(() {
                          routine = r.replace(i, name);
                          message = '';
                        });
                      }
                    },
            ),
        ],
      ),
      Wrap(
        spacing: 6,
        children: [
          for (final n in {20, 30, 45, 60, 80, 90, step.$2}.toList()..sort())
            ChoiceChip(
              label: Text('$n 秒'),
              selected: n == step.$2,
              onSelected: saving ? null : (_) => adjust(r, i, n),
            ),
          IconButton(
            tooltip: '减一秒',
            onPressed: saving || step.$2 == 15
                ? null
                : () => adjust(r, i, step.$2 - 1),
            icon: const Icon(Icons.remove),
          ),
          IconButton(
            tooltip: '加一秒',
            onPressed: saving || step.$2 == 90
                ? null
                : () => adjust(r, i, step.$2 + 1),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      const Divider(),
    ],
    Text(r.summary.split('\n').last),
    if (r.issue case final issue?) Text(issue),
    OutlinedButton(
      onPressed: saving
          ? null
          : () async {
              final time = await showTimePicker(
                context: context,
                initialTime: TimeOfDay(hour: start ~/ 60, minute: start % 60),
              );
              if (active && routine == r && time != null) {
                setState(() {
                  start = time.hour * 60 + time.minute;
                  message = '';
                });
              }
            },
      child: Text(
        '今天开始 · ${TimeOfDay(hour: start ~/ 60, minute: start % 60).format(context)}',
      ),
    ),
    FilledButton(
      onPressed: saving || r.issue != null ? null : adopt,
      child: const Text('采用到今天'),
    ),
    TextButton(
      onPressed: saving ? null : () => setState(discard),
      child: const Text('放弃草稿'),
    ),
  ];

  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  bool busy = false;
  int generation = 0;
  String message = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(reset);
    chat =
        ChatConnection(widget.repo, widget.owner, ref.read(chatClientFactory))
          ..foreground = (() =>
              active &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed)
          ..confirmBudget = (notice) async =>
              active && await confirm('月度预算提醒', notice, '继续发送');
  }

  void reset() {
    chat.close();
    answers.clear();
    setState(() {
      discard();
      generation++;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && busy) cancel();
    if (state == AppLifecycleState.paused && routine != null) {
      generation++;
      setState(discard);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(reset);
    chat.close();

    super.dispose();
  }

  void cancel() {
    generation++;
    chat.cancel();
    setState(() {
      busy = false;
      message = '已取消，可返回手动安排。已发请求可能计费。';
    });
  }

  Future<bool> confirm(String title, String body, String button) async {
    final id = generation;
    bool closed = false;
    void finish(BuildContext c, bool accepted) {
      if (closed) return;
      closed = true;
      Navigator.pop(c, accepted);
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, value, child) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(active ? body : '账号已变化'),
          actions: [
            TextButton(
              onPressed: () => finish(c, false),
              child: const Text('取消'),
            ),
            if (active)
              FilledButton(
                onPressed: () => finish(c, true),
                child: Text(button),
              ),
          ],
        ),
      ),
    );
    return active && id == generation && ok == true;
  }

  Future<void> preview() async {
    if (!active || busy || saving) return;
    day = planDay(DateTime.now());
    start = old?.start ?? 1080;
    discard();
    final request = TrainingRequest(answers);
    final id = ++generation;
    bool valid() => active && id == generation;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final choice = await chat.load();
      if (!valid()) return;
      if (choice == null || !choice.enabled) {
        throw const ChatIssue('请先在我的助手启用模型。');
      }
      if (!await confirm(
        '本次外发预览',
        '硅基流动 · ${choice.model}\n第三方可能计费。仅授权以下成人通用需求和格式说明。\n\n${request.prompt}',
        '确认授权并发送',
      )) {
        if (valid()) cancel();
        return;
      }
      final result = await chat.send(
        choice.model,
        request.prompt,
        training: true,
      );
      if (valid()) {
        routine = request.parse(result);
        if (routine == null) message = '无法核实动作或时间，已拒绝草稿。可返回手动安排。';
      }
    } catch (e) {
      if (valid()) message = '${e is ChatIssue ? e.message : "生成失败。"} 可返回手动安排。';
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('训练草稿')),
    body: !active
        ? const Text('账号或家庭已变化，请返回。')
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('仅供成人参考，不含个人记录。确认采用前不改动计划。'),
                for (final field in fields.entries) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(field.key),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final value in field.value)
                        ChoiceChip(
                          label: Text(value),
                          selected: answers[field.key] == value,
                          onSelected: busy || saving
                              ? null
                              : (_) => setState(() {
                                  answers[field.key] = value;
                                  discard();
                                }),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                if (routine case final r?)
                  ...review(r)
                else if (busy)
                  OutlinedButton(onPressed: cancel, child: const Text('取消生成'))
                else
                  FilledButton(
                    onPressed: answers.length == fields.length ? preview : null,
                    child: const Text('预览外发内容'),
                  ),
                if (message.isNotEmpty) Text(message),
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(context),
                  child: const Text('返回手动安排'),
                ),
              ],
            ),
          ),
  );
}
