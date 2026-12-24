import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_service.dart';
import 'identity/data/identity_repository.dart';

const fields = {
  '目标': ['日常活动', '力量练习'],
  '可用时间': ['5 分钟', '10 分钟', '15 分钟'],
  '器材': ['无器材', '有哑铃'],
  '经验': ['入门', '有基础'],
  '排除项': ['排除跳跃', '不排除跳跃'],
};

enum Movement {
  march('原地踏步'),
  step('左右移步'),
  reach('站姿伸展'),
  squat('徒手半蹲', strength: true),
  raise('站姿提踵', strength: true),
  curl('哑铃弯举', strength: true, weight: true),
  jump('开合跳', jumping: true, advanced: true);

  const Movement(
    this.label, {
    this.strength = false,
    this.weight = false,
    this.jumping = false,
    this.advanced = false,
  });
  final String label;
  final bool strength, weight, jumping, advanced;
}

class TrainingRequest {
  TrainingRequest(Map<String, String> input)
    : values = Map.unmodifiable(input) {
    if (values.length != fields.length ||
        fields.entries.any((e) => !e.value.contains(values[e.key]))) {
      throw const FormatException();
    }
  }
  final Map<String, String> values;
  int get seconds => int.parse(values['可用时间']!.split(' ').first) * 60;
  List<String> get allowed => [
    for (final m in Movement.values)
      if ((!m.weight || values['器材'] == '有哑铃') &&
          (!m.jumping || values['排除项'] == '不排除跳跃') &&
          (!m.advanced || values['经验'] == '有基础') &&
          (values['目标'] != '力量练习' || m.strength))
        m.label,
  ];
  String get prompt => [
    '请为成人生成训练草稿。',
    for (final key in fields.keys) '$key：${values[key]}',
    '仅可选：${allowed.join("、")}。仅返回 JSON 数组 [总秒数,[[动作名,动作秒数,随后间歇秒数],...]]。',
    '2 至 12 步，每步 15 至 90 秒，间歇 5 至 60 秒，末步间歇为 0。用整数，总时长含间歇，恰好 $seconds 秒。',
  ].join('\n');

  String? verify(String response) {
    if (response.length > 2000) return null;
    try {
      final data = jsonDecode(response);
      if (data is! List ||
          data.length != 2 ||
          data.first is! int ||
          data.first != seconds) {
        return null;
      }
      final steps = data.last;
      if (steps is! List || steps.length < 2 || steps.length > 12) return null;
      int total = 0;
      final lines = <String>[];
      for (final (i, row) in steps.indexed) {
        if (row is! List || row.length != 3 || !allowed.contains(row[0])) {
          return null;
        }
        final work = row[1], rest = row[2];
        if (work is! int ||
            rest is! int ||
            work < 15 ||
            work > 90 ||
            (i == steps.length - 1 ? rest != 0 : rest < 5 || rest > 60)) {
          return null;
        }
        total += work + rest;
        lines.add('${i + 1}. ${row[0]} · $work 秒 · 间歇 $rest 秒');
      }
      if (total != seconds) return null;
      return [...lines, '总时长 ${total ~/ 60} 分钟（含间歇）'].join('\n');
    } on FormatException {
      return null;
    }
  }
}

class TrainingDraft extends ConsumerStatefulWidget {
  const TrainingDraft(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  ConsumerState<TrainingDraft> createState() => _TrainingDraftState();
}

class _TrainingDraftState extends ConsumerState<TrainingDraft>
    with WidgetsBindingObserver {
  final answers = <String, String>{};
  late final ChatConnection chat;
  final revision = IdentityRepository.sessionRevision.value;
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
      message = '';
      generation++;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && busy) cancel();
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
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            if (active)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(button),
              ),
          ],
        ),
      ),
    );
    return active && id == generation && ok == true;
  }

  Future<void> preview() async {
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
        message = request.verify(result) ?? '无法核实动作或时间，已拒绝草稿。可返回手动安排。';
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
                const Text('仅供成人参考，不含个人记录。草稿不会保存或改动计划。'),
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
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                  answers[field.key] = value;
                                  message = '';
                                }),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                if (busy)
                  OutlinedButton(onPressed: cancel, child: const Text('取消生成'))
                else
                  FilledButton(
                    onPressed: answers.length == fields.length ? preview : null,
                    child: const Text('预览外发内容'),
                  ),
                if (message.isNotEmpty) Text(message),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('返回手动安排'),
                ),
              ],
            ),
          ),
  );
}
