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
      final previous = chosen.toList();
      rows = data.items;
      chosen
        ..clear()
        ..addAll(
          rows.where(
            (r) => previous.any(
              (i) =>
                  i.creator == r.creator &&
                  i.recipient == r.recipient &&
                  i.asset == r.asset,
            ),
          ),
        );
      message = result;
    } catch (_) {
      chosen.clear();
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

  final chosen = <ContentRow>{};
  String permission = 'view';

  Future<void> submit(List<ContentRow> items, String mode, String key) async {
    if (busy || items.isEmpty) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final body = Batch(
        items: [
          for (final r in items)
            Selection(
              familyId: r.familyId,
              creator: r.creator,
              recipient: r.recipient,
              asset: r.asset,
            ),
        ],
        key: key,
        mode: mode,
      );
      final response = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.batchContent(body, t));
      if (!mounted) return;
      busy = false;
      await load();
      if (mounted && rows.isNotEmpty) {
        setState(
          () => message = response.result.split('\n').toSet().join(' · '),
        );
      }
    } catch (_) {
      if (!mounted) return;
      busy = false;
      await load();
      if (mounted) setState(() => message = '未能确认提交，请核对最新权限后改选。');
    }
  }

  Widget batch(List<ContentRow> family) {
    final selected = family.where(chosen.contains).toList();
    final guarded = ['share', 'export', 'transfer'].contains(permission);
    List<String> missing(ContentRow r) => [
      if (guarded && r.asset == 'group')
        for (final person in ['甲', '乙'])
          if (!r.approvals.split(',').contains(person + permission)) person,
    ];
    Widget pick(String label, Iterable<ContentRow> items) => TextButton(
      onPressed: busy
          ? null
          : () => setState(() {
              chosen
                ..clear()
                ..addAll(items);
            }),
      child: Text(label),
    );
    return ExpansionTile(
      title: Text(
        '批量核对 · ${family.first.home} · ${family.first.familyId.substring(0, 6)}',
      ),
      children: [
        Wrap(
          children: [
            pick('家庭全选', family),
            for (final r in family.where((r) => r.asset == 'spring'))
              pick(
                '成员 · ${r.name} ${r.recipient.substring(0, 6)}',
                family.where((i) => i.recipient == r.recipient),
              ),
            for (final album in family.map((r) => r.album).toSet())
              pick('$album相册', family.where((r) => r.album == album)),
            pick('单条 · 阅读', family.where((r) => r.asset == 'home')),
            pick('单条 · 春游', family.where((r) => r.asset == 'spring')),
            pick('单条 · 合影', family.where((r) => r.asset == 'group')),
            pick('清空', []),
          ],
        ),
        Wrap(
          children: [
            for (final e in labels.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: permission == e.key,
                onSelected: busy
                    ? null
                    : (_) => setState(() => permission = e.key),
              ),
          ],
        ),
        for (final r in family) ...[
          CheckboxListTile(
            value: chosen.contains(r),
            onChanged: busy
                ? null
                : (v) => setState(() {
                    chosen.removeWhere((i) => i.familyId != r.familyId);
                    if (v == true) {
                      chosen.add(r);
                    } else {
                      chosen.remove(r);
                    }
                  }),
            title: Text(
              '${r.name} · ${r.recipient.substring(0, 6)} · ${r.asset == "spring"
                  ? "春游"
                  : r.asset == "home"
                  ? "居家阅读"
                  : "甲乙合影"}',
            ),
            subtitle: Text(
              '当前：${r.permissions.isEmpty ? "无" : r.permissions.split(",").map((k) => labels[k]).join("、")}${missing(r).isEmpty ? "" : " · 缺${missing(r).join("、")}的${labels[permission]}授权，可取消此项"}',
            ),
          ),
        ],
        Wrap(
          children: [
            FilledButton(
              onPressed:
                  busy ||
                      selected.isEmpty ||
                      selected.any((r) => missing(r).isNotEmpty)
                  ? null
                  : () => submit(selected, 'allow', permission),
              child: Text('允许${labels[permission]}（${selected.length}项）'),
            ),
            TextButton(
              onPressed: busy || selected.isEmpty
                  ? null
                  : () => submit(selected, 'deny', permission),
              child: Text('撤销${labels[permission]}（${selected.length}项）'),
            ),
          ],
        ),
      ],
    );
  }

  Widget controls(ContentRow row) {
    final granted = row.permissions.split(',');
    final id = (row.outgoing ? row.recipient : row.creator).substring(0, 6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        if (row.asset == "home") const Text("居家阅读"),
        if (row.asset == "group") const Text("甲乙合影"),
        Text('${row.home} · ${row.familyId.substring(0, 6)}'),
        Text('${row.outgoing ? "授权给" : "来自"} ${row.name} · $id'),
        Wrap(
          children: [
            for (final e in labels.entries)
              if (row.outgoing || granted.contains(e.key))
                TextButton(
                  onPressed: busy
                      ? null
                      : row.asset != "spring"
                      ? () => submit([row], "use", e.key)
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
                for (final id
                    in rows
                        .where((r) => r.outgoing)
                        .map((r) => r.familyId)
                        .toSet())
                  batch(
                    rows.where((r) => r.outgoing && r.familyId == id).toList(),
                  ),
                for (final row in rows.where(
                  (r) => r.outgoing && r.asset == "spring",
                ))
                  controls(row),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
