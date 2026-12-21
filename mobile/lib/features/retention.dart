import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

class RetentionPage extends StatefulWidget {
  const RetentionPage(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<RetentionPage> createState() => _RetentionPageState();
}

class _RetentionPageState extends State<RetentionPage> {
  final revision = IdentityRepository.sessionRevision.value;
  LocalKind kind = LocalKind.diary;
  Plan? current, preview;
  bool busy = false;
  String message = '';
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  Future<bool> verify() async =>
      await widget.repo.diaryOwner() == widget.owner && valid;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({int? days, bool save = false}) async {
    if (busy || !valid) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final result = await retention(
        widget.owner,
        kind,
        verify,
        days: days,
        consent: save ? preview!.digest : null,
      );
      if (!valid) return;
      if (days == null || save) {
        current = result;
        preview = null;
        if (save) message = '已保存';
      } else {
        preview = result;
      }
    } catch (_) {
      preview = null;
      current = null;
      message = '资料或登录状态有变化，请重新读取';
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  String label(int d) => d == 0 ? '持续保留' : '$d 天';
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('保存期限')),
    body: ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (context, _, child) {
        if (!valid) return const Text('请重新登录');
        final p = preview;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              '仅本机 · 本人私人资料\n共享、代管、指派中的待办和待备份日记不参与。云端版本、缓存和回收站另行管理。长期未登录不会删除资料。',
            ),
            Wrap(
              children: [
                for (final k in LocalKind.values)
                  ChoiceChip(
                    label: Text(k == LocalKind.diary ? '日记' : '待办'),
                    selected: k == kind,
                    onSelected: busy
                        ? null
                        : (_) {
                            kind = k;
                            current = preview = null;
                            load();
                          },
                  ),
              ],
            ),
            if (current != null) ...[
              Text('当前：${label(current!.days)}'),
              const Text('首次限期从今天起算，新增从保存日起算。调整沿用原起算日，已到期列为今天。本版只保存计划，不自动清理。'),
              Wrap(
                children: [
                  for (final d in periods)
                    TextButton(
                      onPressed: busy || current!.days == d
                          ? null
                          : () => load(days: d),
                      child: Text(label(d)),
                    ),
                ],
              ),
              if (p != null) ...[
                Text(
                  '改为${label(p.days)} · ${p.days == 0 ? "取消清理计划" : "涉及 ${p.items.length} 条"}',
                ),
                for (final item in p.items) ListTile(title: Text(item)),
                Row(
                  children: [
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() => preview = null),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => load(days: p.days, save: true),
                      child: const Text('确认调整'),
                    ),
                  ],
                ),
              ],
            ],
            if (busy) const LinearProgressIndicator(),
            Text(message),
            if (current == null && !busy)
              TextButton(onPressed: load, child: const Text('重新读取')),
          ],
        );
      },
    ),
  );
}
