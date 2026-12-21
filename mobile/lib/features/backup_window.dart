import 'package:material_ui/material_ui.dart';

// Local simulator only. No device files, credentials or assistant state.
typedef VersionKey = ({String owner, String record, DateTime captured});

class BackupWindow {
  static const lifetime = Duration(days: 30);
  final DateTime Function() clock;
  final bool Function(String owner, String record) authorized;
  final bool Function(String owner, String record) erased;
  final _versions = <VersionKey, String>{};

  BackupWindow(this.clock, this.authorized, this.erased);

  void prune() {
    final cutoff = clock().subtract(lifetime);
    _versions.removeWhere(
      (key, _) =>
          !key.captured.isAfter(cutoff) || erased(key.owner, key.record),
    );
  }

  bool _available(VersionKey key) =>
      !key.captured.isAfter(clock()) &&
      clock().difference(key.captured) < lifetime &&
      authorized(key.owner, key.record) &&
      !erased(key.owner, key.record);

  void importVerified(VersionKey key, String fixture) {
    prune();
    if (_available(key)) _versions.putIfAbsent(key, () => fixture);
  }

  List<VersionKey> list(String owner) {
    prune();
    return _versions.keys
        .where((key) => key.owner == owner && _available(key))
        .toList()
      ..sort((a, b) => b.captured.compareTo(a.captured));
  }

  String? recover(VersionKey key) {
    prune();
    return _available(key) ? _versions[key] : null;
  }
}

Future<void> showBackupDemo(BuildContext context) {
  final start = DateTime.utc(2030);
  var now = start;
  var allowed = true, deleted = false;
  final store = BackupWindow(
    () => now,
    (owner, _) => owner == '小禾' && allowed,
    (_, _) => deleted,
  );
  final recent = (owner: '小禾', record: '春游', captured: start);
  final older = (
    owner: '小禾',
    record: '春游',
    captured: start.subtract(const Duration(days: 29)),
  );
  store.importVerified(older, '约好踏青');
  store.importVerified(recent, '周六去踏青');
  String result = '';
  return showDialog<void>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) {
        final rows = store.list('小禾');
        void change(void Function() action, String reason) {
          update(() {
            action();
            final denied = store.recover(recent) == null;
            result = denied ? '$reason，旧请求已拦截' : '仍可恢复近期版本';
          });
        }

        return AlertDialog(
          title: const Text('模拟云版本'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('仅用虚构日记，不上传。恢复到临时副本，关闭即丢弃。回收站示例期限为 7 天。'),
                Text('可恢复 ${rows.length} 个版本'),
                for (final key in rows)
                  TextButton(
                    onPressed: () => update(() {
                      final copy = store.recover(key);
                      result = copy == null ? '恢复已拦截' : '临时副本：$copy';
                    }),
                    child: Text(
                      '恢复春游 · ${now.difference(key.captured).inDays} 天前',
                    ),
                  ),
                Text(result),
                if (rows.isNotEmpty) ...[
                  TextButton(
                    onPressed: () => change(
                      () => now = start.add(BackupWindow.lifetime),
                      '版本到期',
                    ),
                    child: const Text('模拟经过 30 天'),
                  ),
                  TextButton(
                    onPressed: () => change(() => allowed = false, '已撤权'),
                    child: const Text('模拟撤权'),
                  ),
                  TextButton(
                    onPressed: () => change(() {
                      deleted = true;
                      store.importVerified(recent, '旧离线副本');
                    }, '已永久清除'),
                    child: const Text('模拟永久清除'),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭模拟'),
            ),
          ],
        );
      },
    ),
  );
}
