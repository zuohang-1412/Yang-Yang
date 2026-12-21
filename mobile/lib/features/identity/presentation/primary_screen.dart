import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

class PrimaryScreen extends ConsumerStatefulWidget {
  const PrimaryScreen({super.key});
  @override
  ConsumerState<PrimaryScreen> createState() => _PrimaryState();
}

class _PrimaryState extends ConsumerState<PrimaryScreen> {
  List<PrimaryItem> items = [];
  bool busy = false;
  String message = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([PrimaryItem? row, String action = '']) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final repo = ref.read(identityProvider);
      if (row != null) {
        final result = await repo.authenticated(
          (api, key) => api.primaryDecision(
            PrimaryAction(action: action, ref: row.ref),
            key,
          ),
        );
        if (!mounted) return;
        message = result.state == 'done' ? '交接完成' : '已提交';
      }
      final data = await repo.authenticated(
        (api, key) => api.primaryOptions(key),
      );
      if (mounted) items = data.items;
    } catch (_) {
      items = [];
      message = '未能核实结果，请刷新后核对资格。';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(PrimaryItem row, String action, String label) => OutlinedButton(
    onPressed: busy ? null : () => load(row, action),
    child: Text(label),
  );
  List<Widget> entry(PrimaryItem row) => [
    const Divider(),
    Text('孩子 · ${row.name}'),
    if (row.target.isNotEmpty) Text('接任人秧秧 ID · ${row.target}'),
    Text(switch (row.state) {
      'waiting' => '等待各方确认',
      'denied' => '有人拒绝，原权限不变。',
      'cancelled' => '申请已撤回。',
      'protected' => '已登记保护申请，保留原代管，等待人工核实。',
      'changed' => '申请已过期或资格有变，请重新核对。',
      'blocked' => '监护资格待核实，暂不能移交。',
      _ => row.target.isEmpty ? '暂无有效共同代管人，离开前请先申请保护。' : '请核实接任人。',
    }),
    if (row.vote) ...[
      button(row, 'agree', '同意移交'),
      button(row, 'deny', '拒绝移交'),
    ] else if (row.state == 'waiting')
      button(row, 'cancel', '撤回移交')
    else if (row.target.isEmpty && row.state != 'protected')
      button(row, 'protect', '申请档案保护')
    else if (row.target.isNotEmpty && row.state != 'blocked')
      button(row, 'apply', '确认并发起移交'),
  ];
  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('移交主要代管权')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Note(
              Icons.swap_horiz_rounded,
              '交接生效后，原主要代管人停止代管，接任的共同代管人转为主要代管人，依赖代管的照护邀请和权限将暂停。原账号、亲属关系、成长记录、署名和独立分享保留。',
              title: '交接后的变化',
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            const Text(
              '仅改变秧秧内权限。双方确认，未成年人还需全体有效监护人确认，已绑定账号需本人确认。身兼多项身份时一次确认有效。',
            ),
            const Section("待处理"),
            if (message.isNotEmpty) Text(message),
            if (!busy && items.isEmpty && message.isEmpty)
              const Text('暂无可移交档案或待确认申请。'),
            for (final row in items)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    spacing: 10,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: entry(row),
                  ),
                ),
              ),
            TextButton(
              onPressed: busy ? null : () => load(),
              child: Text(busy ? '核对中…' : '刷新'),
            ),
          ],
        ),
      ),
    );
  }
}
