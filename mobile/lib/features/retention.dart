import 'backup_window.dart';

import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'legacy_preferences.dart';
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

  Future<void> manage(bool clear) async {
    if (busy || !valid) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final n = await managePreviewCache(widget.owner, verify, clear: clear);
      message = clear ? '已清理 $n 份预览，原件保留' : '可清理 $n 份预览';
    } catch (_) {
      message = '未完成，请核对登录状态后重试';
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  Future<void> clearLegacy() async {
    if (!valid || busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理旧版助手记忆？'),
        content: const Text('仅删除本机当前账号在个人和现有家庭中保存的旧偏好。日记、待办和家人资料都会保留。清理后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !valid || busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final spaces = await widget.repo.authenticated((api, token) async {
        final policy = await api.preferencePolicy(token);
        if (policy.owner != widget.owner ||
            !policy.allowed ||
            !await verify()) {
          throw StateError('session');
        }
        final homes = await api.myFamilies(token);
        return {'personal', for (final h in homes.items) h.familyId};
      });
      var removed = 0;
      for (final id in spaces) {
        removed += await LegacyPreferences(widget.owner, id).clear(verify);
      }
      message = removed == 0 ? '没有需要清理的旧版记忆。' : '已清理旧版助手记忆。';
    } catch (_) {
      message = '未能完成清理，请检查网络和账号后重试。';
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
            if (preview == null) ...[
              const Divider(),
              Text(
                '云备份 · 本地模拟规则\n默认保留近 ${BackupWindow.lifetime.inDays} 天的可恢复版本，回收站单独计时。恢复前重验权限与永久清除状态。尚未上传。',
              ),
              TextButton(
                onPressed: () => showBackupDemo(context),
                child: const Text('试用模拟云版本'),
              ),
              const Text('本机日志 · 到期后下次打开资料库清除'),
              Text('安全日志 · 核查本人访问 · ${PolicyEvent.checked.ttl.inDays} 天'),
              Text('操作日志 · 核对清缓存操作 · ${PolicyEvent.cleared.ttl.inDays} 天'),
              const Text('仅记录事件类型与时间。清预览缓存保留原件和记录。新版对话不读取旧版助手记忆。'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: busy ? null : () => manage(false),
                    child: const Text('检查预览缓存'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => manage(true),
                    child: const Text('清理预览缓存'),
                  ),
                  TextButton(
                    onPressed: busy ? null : clearLegacy,
                    child: const Text('清理旧版助手记忆'),
                  ),
                ],
              ),
            ],
            Text(message),
            if (current == null && !busy)
              TextButton(onPressed: load, child: const Text('重新读取')),
          ],
        );
      },
    ),
  );
}
