part of 'diary.dart';

extension _ArchiveView on _DiaryState {
  Future<void> archiveAction([Map<String, dynamic>? row]) async {
    final here = captureVisit();
    final data = marks!;
    final id = row?['id'] as String?;
    final archived = id != null && data.contains(id);
    final synced = id != null && data.remote.contains(data.key(id));
    final repo = ref.read(identityProvider);
    bool valid() => here() && owner == data.owner && marks == data;
    final choice = id == null
        ? 'sync'
        : await showDialog<String>(
            context: context,
            builder: (c) => AlertDialog(
              title: Text(archived ? '移出往事归档？' : '收入往事归档？'),
              content: const Text(
                '默认不在首页、年度回忆、照片推荐或助手提醒中出现。原件、备份选择和独立授权不变。仅本机的设置不随换机迁移。选择同步会将本篇的替代编号和归档状态发送给服务，仅本人受信设备可核对。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('取消'),
                ),
                if (!synced)
                  TextButton(
                    onPressed: () => Navigator.pop(c, 'local'),
                    child: const Text('仅本机'),
                  ),
                if (synced || !archived)
                  TextButton(
                    onPressed: () => Navigator.pop(c, 'sync'),
                    child: const Text('同步本篇设置'),
                  ),
              ],
            ),
          );
    if (choice == null || !valid()) return;
    archiveRedraw(() => busy = true);
    try {
      if (await repo.diaryOwner() != data.owner || !valid()) return;
      if (choice == 'sync') {
        await data.sync(repo, row: id, value: !archived);
      }
      if (id != null && (choice == 'local' || archived)) {
        await data.setLocal(id, !archived);
      }
      await refreshDerivatives(data.owner);
      if (!valid()) return;
      clearExport();
      selection = null;
      day = null;
      status = id == null
          ? '已核对本人归档设置'
          : archived
          ? '已移出往事归档'
          : '已收入往事归档';
    } catch (_) {
      if (valid()) status = '未能确认，请在受信设备联网核对归档';
    } finally {
      if (valid()) archiveRedraw(() => busy = false);
    }
  }
}
