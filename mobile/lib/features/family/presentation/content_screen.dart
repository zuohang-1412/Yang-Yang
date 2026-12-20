import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';

class ContentScreen extends ConsumerStatefulWidget {
  const ContentScreen({super.key});
  @override
  ConsumerState<ContentScreen> createState() => _ContentState();
}

class _ContentState extends ConsumerState<ContentScreen> {
  static const labels = {
    'view': '查看',
    'react': '互动',
    'record': '代记',
    'edit': '编辑',
    'download': '下载',
    'share': '分享',
    'export': '导出',
    'transfer': '转交',
  };
  List<ContentRow> rows = [];
  String message = '';
  bool busy = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([ContentAction? action]) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    final repo = ref.read(identityProvider);
    try {
      final result = action == null
          ? ''
          : (await repo.authenticated((api, t) => api.contentAction(action, t)))
                .result;
      final data = await repo.authenticated((api, t) => api.contentList(t));
      if (!mounted) return;
      rows = data.items;
      message = result;
    } catch (_) {
      rows = [];
      message = '无法核实权限，请刷新后重试。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget controls(ContentRow row) {
    final granted = row.permissions.split(',');
    final id = (row.outgoing ? row.recipient : row.creator).substring(0, 6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text('${row.home} · ${row.familyId.substring(0, 6)}'),
        Text('${row.outgoing ? "授权给" : "来自"} ${row.name} · $id'),
        Wrap(
          children: [
            for (final e in labels.entries)
              if (row.outgoing || granted.contains(e.key))
                TextButton(
                  onPressed: busy
                      ? null
                      : () => load(
                          ContentAction(
                            familyId: row.familyId,
                            creator: row.creator,
                            recipient: row.recipient,
                            key: e.key,
                            mode: !row.outgoing
                                ? 'use'
                                : granted.contains(e.key)
                                ? 'deny'
                                : 'allow',
                          ),
                        ),
                  child: Text(
                    '${row.outgoing ? (granted.contains(e.key) ? "撤销" : "允许") : "使用"}${e.value}',
                  ),
                ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('内容权限'),
      actions: [
        IconButton(
          onPressed: busy ? null : () => load(),
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(),
          if (message.isNotEmpty) Text(message),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  '春游 · 本地模拟记录\n每项单独生效。查看仅提供预览，下载可取原件。分享摘要或转交副本至接收人模拟收件箱，撤销无法收回已另存的副本。',
                ),
                if (!busy && rows.isEmpty && message.isEmpty)
                  const Text('暂无可授权的成年家人'),
                for (final row in rows.where((r) => !r.outgoing)) controls(row),
                for (final row in rows.where((r) => r.outgoing)) controls(row),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
