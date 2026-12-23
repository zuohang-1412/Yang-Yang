import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app/design.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

Future<void> openTodayChecklist(
  BuildContext context,
  IdentityRepository repository,
  String owner,
  int revision,
) async {
  bool current() => revision == IdentityRepository.sessionRevision.value;
  try {
    if (!current() || await repository.diaryOwner() != owner || !current()) {
      return;
    }
    final tasks = await todoRows(owner);
    if (await repository.diaryOwner() != owner ||
        !current() ||
        !context.mounted ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final now = DateTime.now();
    final available =
        tasks
            .where(
              (r) =>
                  r.mine == 0 &&
                  r.peer == 0 &&
                  r.due != 0 &&
                  (r.state == null || r.state!.startsWith('draft:')) &&
                  DateUtils.isSameDay(
                    DateTime.fromMillisecondsSinceEpoch(r.due),
                    now,
                  ),
            )
            .toList()
          ..sort((a, b) => a.due.compareTo(b.due));
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TodayChecklist(
        rows: available,
        owner: owner,
        repository: repository,
        revision: revision,
      ),
    );
  } catch (_) {
    if (context.mounted && current()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂时无法整理待办，请重试。')));
    }
  }
}

class TodayChecklist extends StatefulWidget {
  const TodayChecklist({
    required this.owner,
    required this.repository,
    required this.rows,
    required this.revision,
    super.key,
  });
  final String owner;
  final IdentityRepository repository;
  final List<TodoRow> rows;
  final int revision;
  @override
  State<TodayChecklist> createState() => _TodayChecklistState();
}

class _TodayChecklistState extends State<TodayChecklist> {
  late final selected = widget.rows.map((e) => e.id).toSet();
  bool preview = false;
  String line(TodoRow item) {
    final d = DateTime.fromMillisecondsSinceEpoch(item.due);
    return '${d.toIso8601String().substring(11, 16)}　${item.title}';
  }

  String get text => widget.rows
      .where((e) => selected.contains(e.id))
      .map((r) => '□ ${line(r)}')
      .join('\n');
  Future<void> copy() async {
    try {
      if (await widget.repository.diaryOwner() != widget.owner ||
          !mounted ||
          widget.revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      await Clipboard.setData(ClipboardData(text: text));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已复制今日清单')));
      Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('复制失败，请长按清单手动复制。')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, current, _) => current != widget.revision
        ? const SizedBox.shrink()
        : SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Image.asset(
                        'assets/bud.png',
                        width: 38,
                        excludeFromSemantics: true,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(child: Text('整理今日清单', style: Leaf.title)),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                        tooltip: '关闭',
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (widget.rows.isEmpty)
                    const Text('今天没有未完成的个人待办。')
                  else if (preview) ...[
                    Surface(color: Leaf.mint, child: SelectableText(text)),
                    const SizedBox(height: 10),
                    const Text(
                      '只复制所选时间和标题。剪贴板内容可能被其他应用读取。',
                      style: Leaf.caption,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: copy, child: const Text('复制清单')),
                    TextButton(
                      onPressed: () => setState(() => preview = false),
                      child: const Text('重新选择'),
                    ),
                  ] else ...[
                    const Text(
                      '选择几件事，按时间排成清单。只在本机整理，不会自动发送。',
                      style: Leaf.caption,
                    ),
                    for (final item in widget.rows)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: selected.contains(item.id),
                        title: Text(line(item)),
                        onChanged: (on) => setState(() {
                          if (on == true) {
                            selected.add(item.id);
                          } else {
                            selected.remove(item.id);
                          }
                        }),
                      ),
                    FilledButton(
                      onPressed: selected.isEmpty
                          ? null
                          : () => setState(() => preview = true),
                      child: const Text('预览清单'),
                    ),
                  ],
                ],
              ),
            ),
          ),
  );
}
