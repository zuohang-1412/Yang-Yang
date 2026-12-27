import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../data/identity_repository.dart';

String ageTitle(String mode) => switch (mode) {
  'shared' => '亲子共读',
  'school' => '成长模式',
  'teen' => '青少年模式',
  'ordinary' => '普通模式',
  _ => '生日待核实',
};

class IndependentScreen extends ConsumerStatefulWidget {
  const IndependentScreen({super.key});
  @override
  ConsumerState<IndependentScreen> createState() => _IndependentState();
}

class _IndependentState extends ConsumerState<IndependentScreen> {
  final revision = IdentityRepository.sessionRevision.value;
  void invalidate() {
    receipt.clear();
    setState(() {
      items = [];
      busy = false;
      message = '账号已变化，请返回。';
    });
  }

  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  final receipt = TextEditingController();
  List<TransferItem> items = [];
  bool busy = false;
  String message = '';
  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(invalidate);
    load();
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(invalidate);
    receipt.dispose();
    super.dispose();
  }

  Future<void> load([TransferItem? row, String action = '']) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      final repo = ref.read(identityProvider);
      if (row != null) {
        final result = await repo.authenticated(
          (api, key) => api.transferProfile(
            TransferAction(
              action: action,
              ref: row.ref,
              receipt: row.adult ? receipt.text.trim() : '',
            ),
            key,
          ),
        );
        if (!current) return;
        receipt.clear();
        message = result.state == 'done' ? '交接完成' : '已提交';
      }
      final data = await repo.authenticated((api, key) => api.transfers(key));
      if (current) items = data.items;
    } catch (_) {
      if (!current) return;
      receipt.clear();
      items = [];
      message = '未能核实结果，请刷新后核对资格或本人凭证。';
    } finally {
      if (current) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Widget button(TransferItem row, String action, String label) =>
      OutlinedButton(
        onPressed: busy ? null : () => load(row, action),
        child: Text(label),
      );
  List<Widget> entry(TransferItem row) {
    final state = row.state;
    return [
      const Divider(),
      Text(row.owner ? '我的档案 · ${row.name}' : '监护确认 · ${row.name}'),
      Text(switch (state) {
        'young' => '未满 14 岁或生日待核实，暂不能申请。',
        'waiting' => '等待全部有效监护人同意。失联时可申请复核。',
        'denied' => '有监护人不同意，已暂缓。仍可登录。',
        'blocked' => '监护资格待核实，已暂缓。',
        'appealed' => '已登记人工复核申请（本地模拟），原权限不变。',
        'changed' => '资格或授权有变化，请重新申请。',
        'done' => '已由本人独立管理',
        _ => '可由本人申请。',
      }),
      if (!row.owner) ...[
        button(row, 'agree', '同意交接'),
        button(row, 'deny', '暂不同意'),
      ] else if (state != 'done' && state != 'young') ...[
        if (row.adult) ...[
          const Text('已满 18 岁，本人核验后即可结束代管，无需监护人同意。'),
          TextField(
            controller: receipt,
            obscureText: true,
            decoration: const InputDecoration(labelText: '本人核验凭证（本地模拟）'),
          ),
          button(row, 'apply', '核验并结束代管'),
        ] else if (state != 'waiting')
          button(row, 'apply', '申请独立管理'),
        if (!row.adult && ['waiting', 'denied', 'blocked'].contains(state))
          button(row, 'appeal', '申请人工复核'),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(identityProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('独立管理档案')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Note(
              Icons.verified_user_outlined,
              '交接生效后，所有代管人将停止代管，依赖代管的照护邀请和权限将暂停。原账号、亲属关系、成长记录、署名和独立分享保留。',
              title: '结束代管后的变化',
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            const Text('14～17 岁需全部有效监护人确认。暂缓不影响登录。'),
            const Section("待处理"),
            if (message.isNotEmpty) Text(message),
            if (!busy && items.isEmpty && message.isEmpty)
              const Text('暂无已绑定的本人档案或待确认申请。'),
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
