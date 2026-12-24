import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class BabyLetters extends StatefulWidget {
  const BabyLetters({
    super.key,
    required this.repository,
    required this.owner,
    required this.revision,
    required this.pregnant,
    required this.enabled,
    required this.active,
    required this.reminder,
    required this.onReminder,
  });
  final IdentityRepository repository;
  final String owner;
  final int revision;
  final bool pregnant, enabled, reminder;
  final bool Function() active;
  final ValueChanged<bool> onReminder;
  @override
  State<BabyLetters> createState() => _LettersState();
}

class _LettersState extends State<BabyLetters> {
  final draft = TextEditingController();
  List<BabyLetter>? rows;
  List<LetterChild>? options;
  LetterChild? choice;
  int? opened;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  bool active() => mounted && widget.active();
  void reset() {
    opened = null;
    options = null;
    choice = null;
    error = null;
  }

  Future<void> run(Future<void> Function() work) async {
    if (!active() || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await work();
    } catch (_) {
      if (active()) {
        options = null;
        choice = null;
        error = '未能核实状态，请重新读取。关联需要联网并有有效代管权限。';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void load({bool save = false, bool link = false}) {
    if (save && draft.text.trim().isEmpty) {
      setState(() => error = '请先写下想说的话');
      return;
    }
    run(() async {
      final result = await widget.repository.letters(
        widget.owner,
        widget.revision,
        active: active,
        expected: rows,
        body: save ? draft.text : null,
        index: link ? opened : null,
        child: link ? choice : null,
      );
      if (!active()) return;
      final selected = opened;
      reset();
      rows = result;
      if (link) opened = selected;
      if (save) {
        draft.clear();
        opened = result.length - 1;
      }
    });
  }

  void check() => run(() async {
    options = null;
    choice = null;
    final items = await widget.repository.letterChildren(
      widget.owner,
      widget.revision,
    );
    if (active()) options = items;
  });
  Widget action(String label, VoidCallback callback) => OutlinedButton(
    onPressed: busy || !widget.enabled ? null : callback,
    child: Text(label),
  );

  @override
  Widget build(BuildContext context) {
    final list = rows;
    final index = opened;
    final target = index == null ? null : list![index].target;
    final candidates = options;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.pregnant && widget.reminder) const Text('回看提醒 · 有空时读读自己的信'),
        if (list == null)
          action(widget.pregnant ? '给未来的宝宝写信' : '私人书信', () => load())
        else ...[
          const Text('给未来的宝宝写信 · 本机加密保存，不备份，不分享或投递。无需建档。'),
          Text('署名 · 本人 ${widget.owner} · 仅自己可见'),
          if (widget.pregnant && list.isNotEmpty)
            action(
              widget.reminder ? '关闭回看提醒' : '开启回看提醒（仅在个人工具内）',
              () => run(() async {
                final value = await widget.repository.letterReminder(
                  widget.owner,
                  widget.revision,
                  enable: !widget.reminder,
                  active: active,
                );
                if (active()) widget.onReminder(value);
              }),
            ),
          TextField(
            controller: draft,
            enabled: !busy && widget.enabled,
            maxLines: 4,
            maxLength: 2000,
            enableSuggestions: false,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(labelText: '想对宝宝说的话'),
          ),
          action('保存新信', () => load(save: true)),
          if (list.isEmpty) const Text('还没有保存的信'),
          for (var i = list.length - 1; i >= 0; i--) ...[
            action(
              '第 ${i + 1} 封 · ${list[i].date}',
              () => setState(() {
                reset();
                if (i != index) opened = i;
              }),
            ),
            if (i == index) ...[
              Text(list[i].body),
              if (target == null)
                action('出生后选择孩子', check)
              else ...[
                action('联网核对关联', check),
                Text(
                  candidates
                          ?.where((c) => c.target == target)
                          .firstOrNull
                          ?.label ??
                      '已关联 · 未核实前隐藏档案',
                ),
                action('解除关联并保留原信', () => load(link: true)),
              ],
              if (target == null && candidates != null) ...[
                if (candidates.isEmpty) const Text('暂无可关联的代管档案，原信已保留'),
                for (final c in candidates)
                  action(c.label, () => setState(() => choice = c)),
                if (choice case final selected?) ...[
                  Text('请核对 ${selected.label}。关联仅供自己标记，不改变署名与可见范围。'),
                  action('我确认孩子已出生并关联此档案', () => load(link: true)),
                ],
                action(
                  '暂不关联',
                  () => setState(() {
                    choice = null;
                    options = null;
                  }),
                ),
              ],
            ],
          ],
          action(
            '收起并清空未保存文字',
            () => setState(() {
              draft.clear();
              rows = null;
              reset();
            }),
          ),
        ],
        if (error != null) ...[Text(error!), action('重新读取书信', () => load())],
        if (busy) const LinearProgressIndicator(),
      ],
    );
  }
}
