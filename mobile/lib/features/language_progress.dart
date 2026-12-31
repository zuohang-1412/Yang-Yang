import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'scene_practice.dart';
import 'identity/data/identity_repository.dart';

class LanguageProgress extends StatefulWidget {
  const LanguageProgress(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<LanguageProgress> createState() => _ProgressState();
}

class _ProgressState extends State<LanguageProgress>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  final inputs = List.generate(6, (_) => TextEditingController());
  CourseBoard? board;
  Timer? timer;
  int epoch = 0;
  bool active = true, busy = false, interrupted = false, practiceOpen = false;
  String message = '', track = '主线', ref = '';
  String value(int index) => inputs[index].text.trim();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    refresh();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    reset();
    practiceOpen = false;
    ref = '';
    setState(() {
      board = null;
      busy = false;
      message = '请重新核对授权';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (practiceOpen) interrupted = true;
    active = state == AppLifecycleState.resumed;
    clear();
    if (active) refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    for (final c in inputs) {
      c.dispose();
    }
    super.dispose();
  }

  int revision = 0;
  CourseChild? get child =>
      board?.children.where((c) => c.authorization == ref).firstOrNull;
  void reset([CourseEntry? e]) {
    revision = e?.revision ?? 0;
    track = e?.track ?? '主线';
    for (final c in inputs) {
      c.clear();
    }
    if (e != null) {
      final fields = [
        e.language,
        e.textbook,
        e.level,
        e.unit,
        e.sound,
        e.observation,
      ];
      for (var i = 0; i < fields.length; i++) {
        inputs[i].text = fields[i];
      }
    }
    message = '';
  }

  Future<void> refresh([CourseUpdate? update]) async {
    if (!active ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    final ticket = ++epoch;
    timer?.cancel();
    if (update != null) setState(() => busy = true);
    try {
      final next = await widget.repo
          .authenticatedOwner(widget.owner, (api, t) async {
            if (update != null) await api.saveLanguage(update, t);
            return api.languageProgress(t);
          })
          .timeout(const Duration(seconds: 4));
      if (!mounted || epoch != ticket) return;
      setState(() {
        board = next;
        busy = false;
        if (ref.isNotEmpty && child == null) {
          reset();
          ref = '';
          message = '代管权限已变化';
        } else if (update != null) {
          reset();
          message = '进度已保存';
        } else if (revision > 0 &&
            !child!.entries.any(
              (e) =>
                  e.language == value(0) &&
                  e.textbook == value(1) &&
                  e.track == track &&
                  e.revision == revision,
            )) {
          reset();
          message = '进度已变化，请重新选择';
        }
      });
      timer = Timer(const Duration(seconds: 5), refresh);
    } catch (_) {
      if (!mounted || epoch != ticket) return;
      clear();
      setState(() => message = '未能确认最新进度，请重试并核对后再填写');
    }
  }

  void save() {
    if ([0, 1, 2, 3].any((i) => value(i).isEmpty)) {
      setState(() => message = '请填写语言、教材、级别和单元');
      return;
    }
    if (revision == 0 &&
        child!.entries.any(
          (e) =>
              e.language == value(0) &&
              e.textbook == value(1) &&
              e.track == track,
        )) {
      setState(() => message = '已有这条进度，请从上方选择续记');
      return;
    }
    refresh(
      CourseUpdate(
        authorization: ref,
        language: value(0),
        textbook: value(1),
        track: track,
        level: value(2),
        unit: value(3),
        sound: value(4),
        observation: value(5),
        revision: revision,
      ),
    );
  }

  Widget field(int i, String label, int max) => TextField(
    key: ValueKey('course$i'),
    controller: inputs[i],
    maxLength: max,
    enabled: !busy && (revision == 0 || i > 1),
    decoration: InputDecoration(labelText: label),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('语言进度')),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('选择代管的孩子。每条进度由当前有效代管人共同续记。'),
            if (board?.children.isEmpty == true) const Text('暂无可代管的孩子'),
            for (final c in board?.children ?? <CourseChild>[])
              ListTile(
                selected: ref == c.authorization,
                title: Text(c.nickname),
                subtitle: Text('档案标记 · ${c.authorization.substring(0, 8)}'),
                onTap: busy
                    ? null
                    : () => setState(() {
                        if (ref == c.authorization) return;
                        reset();
                        interrupted = false;
                        practiceOpen = false;
                        ref = c.authorization;
                      }),
              ),
            if (interrupted) const Text('练习已中断。请重新选择孩子，允许麦克风后再点开始录音，也可直接手记。'),
            if (message.isNotEmpty) Text(message),
            if (board == null && message.isNotEmpty)
              OutlinedButton(onPressed: refresh, child: const Text('重试')),
            if (child case final kid?) ...[
              ExpansionTile(
                key: ValueKey(ref),
                onExpansionChanged: (open) =>
                    setState(() => practiceOpen = open),
                title: const Text('跟读与情景对话'),
                children: [
                  if (practiceOpen)
                    ScenePractice(widget.owner, ref, () async {
                      final selected = kid.authorization;
                      await refresh();
                      return mounted &&
                          active &&
                          child?.authorization == selected &&
                          !busy;
                    }),
                ],
              ),
              for (final e in kid.entries)
                ListTile(
                  title: Text('${e.language} · ${e.textbook} · ${e.track}'),
                  subtitle: Text(
                    '第 ${e.level} 级 · 第 ${e.unit} 单元${e.sound.isEmpty ? "" : " · 字母音 ${e.sound}"}',
                  ),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: busy ? null : () => setState(() => reset(e)),
                ),
              OutlinedButton(
                onPressed: busy ? null : () => setState(() => reset()),
                child: const Text('新增课程线'),
              ),
              Text('${kid.nickname} · ${revision == 0 ? "新增" : "续记"} · $track'),
              if (revision == 0)
                Wrap(
                  spacing: 12,
                  children: [
                    for (final name in ['主线', '拼读'])
                      ChoiceChip(
                        label: Text(name == '拼读' ? '自然拼读' : name),
                        selected: track == name,
                        onSelected: busy
                            ? null
                            : (_) => setState(() {
                                track = name;
                                inputs[4].clear();
                                inputs[5].clear();
                              }),
                      ),
                  ],
                ),
              field(0, '语言', 24),
              field(1, '教材（含版本）', 64),
              field(2, '级别', 24),
              field(3, '单元', 32),
              if (track == '拼读') field(4, '字母音（选填）', 32),
              field(5, '家长观察（选填）', 160),
              const Text('观察属于整条课程线，仅自己可见，非当前单元评价。'),
              FilledButton(
                onPressed: busy ? null : save,
                child: const Text('保存进度'),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
