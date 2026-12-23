import 'package:material_ui/material_ui.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'expenses.dart';

class ReviewLink extends StatelessWidget {
  const ReviewLink(this.repo, {super.key, this.family});
  final IdentityRepository repo;
  final String? family;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.fact_check_outlined),
    title: const Text('核对共同账与未完事项'),
    subtitle: const Text('解除后也可从待办进入，双方各自决定'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Review(repo, family)),
    ),
  );
}

class _Review extends StatefulWidget {
  const _Review(this.repo, this.family);
  final IdentityRepository repo;
  final String? family;
  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && session == IdentityRepository.sessionRevision.value;
  List<ExpenseBook> books = [];
  SharedReview? data;
  bool busy = false, visible = false;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      load();
      return;
    }
    generation++;
    setState(() {
      data = null;
      books = [];
      visible = false;
      busy = false;
    });
  }

  Future<void> load([SharedDecision? decision]) async {
    if (!current || busy) return;
    final epoch = ++generation;
    setState(() {
      busy = true;
      data = null;
      books = [];
    });
    try {
      final result = await widget.repo.authenticated((api, t) {
        // Secure storage may have yielded while the account changed.
        if (!current || epoch != generation) {
          throw StateError('session changed');
        }
        return decision == null
            ? api.sharedReview(t)
            : api.decideReview(decision, t);
      });
      if (!current || epoch != generation) return;
      final ledger = await widget.repo.authenticated((api, t) {
        if (!current || epoch != generation) {
          throw StateError('session changed');
        }
        return api.expenseBooks(t);
      });
      if (!current || epoch != generation) return;
      data = result;
      books = ledger.books;
    } catch (_) {
      visible = false;
    } finally {
      if (current && epoch == generation) setState(() => busy = false);
    }
  }

  Future<void> record(ReviewGroup group) async {
    String input = '';
    final count = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('登记本人未用课次'),
        content: TextField(
          keyboardType: TextInputType.number,
          maxLength: 5,
          decoration: const InputDecoration(helperText: '只读快照，确认后不能修改'),
          onChanged: (v) => input = v.trim(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () {
              if (RegExp(r'^[0-9]{1,5}$').hasMatch(input)) {
                Navigator.pop(c, int.parse(input));
              }
            },
            child: const Text('确认登记'),
          ),
        ],
      ),
    );
    if (count != null) {
      await load(
        SharedDecision(
          relation: group.relation,
          item: group.relation,
          revision: 0,
          action: 'courses',
          count: count,
        ),
      );
    }
  }

  Widget task(ReviewGroup g, ReviewItem r) {
    final labels = {
      'open': '待决定',
      'offered': '等待接手确认',
      'accepted': '已转交',
      'rejected': '已拒绝，原人保留',
      'kept': '本人保留',
      'cancelled': '已取消',
      'done': '已完成',
      'finished': '接手人已完成',
    };
    Widget button(String key, String title) => TextButton(
      onPressed: () => load(
        SharedDecision(
          relation: g.relation,
          item: r.item,
          revision: r.revision,
          action: key,
        ),
      ),
      child: Text(title),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${r.received ? "对方转来" : "我的安排"} · ${r.title}'),
            if (r.dueMs > 0)
              Text('到期 ${DateTime.fromMillisecondsSinceEpoch(r.dueMs)}'),
            Text(
              r.received && r.state == 'accepted' ? '我已接手' : labels[r.state]!,
            ),
            if (g.ended)
              Wrap(
                children: [
                  if (r.received) ...[
                    if (r.state == 'offered') ...[
                      if (g.transferable) button('accept', '确认接手'),
                      button('reject', '拒绝接手'),
                    ],
                    if (r.state == 'accepted') button('finish', '完成接手事项'),
                  ] else ...[
                    if (['open', 'rejected', 'kept'].contains(r.state)) ...[
                      if (r.state != 'kept')
                        button('keep', '自己保留')
                      else
                        button('done', '标记办完'),
                      if (g.transferable) button('offer', '请对方接手'),
                      button('cancel', '取消我的安排'),
                    ],
                    if (r.state == 'offered') button('withdraw', '撤回并保留'),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget group(ReviewGroup g) {
    final book = books.where((b) => b.relation == g.relation).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        Text(
          '${g.ended ? "已解除" : "解除前预览"} · ${book?.peer ?? "原家庭"} · ${g.relation.substring(0, 8)}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (g.ended) const Text('旧账只读，停止新增共同消费。双方分别处理自己的安排，拒绝或未答复不会阻止解除。'),
        if (!g.transferable) const Text('共享或成员资格已变，不能发起交接'),
        if (book == null || book.entries.isEmpty)
          const Text('暂无可查共同消费')
        else if (visible)
          for (final r in book.entries) ...[
            Text(detail(book, r)),
            if (linkFor(book, r) == null ||
                linkFor(book, r)!.author == r.author)
              settlementPanel(book, r, null),
          ],
        const Text('保留实付与未结垫款。处理待办不会结清垫款或扣课。'),
        Text('本人登记的未用课次 · ${g.remaining.isEmpty ? "未登记" : "${g.remaining} 次"}'),
        if (g.remaining.isEmpty)
          TextButton(onPressed: () => record(g), child: const Text('登记课次快照')),
        if (g.items.isEmpty) const Text('暂无可核对的未完事项'),
        for (final r in g.items) task(g, r),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, _, child) {
      final groups = data?.groups.where(
        (g) => widget.family == null || g.family == widget.family,
      );
      return Scaffold(
        appBar: AppBar(title: const Text('共同事项核对')),
        body: !current
            ? const Text('账号已变更，请返回')
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    TextButton(
                      onPressed: busy ? null : () => load(),
                      child: const Text('刷新核对'),
                    ),
                    if (busy)
                      const Text('核对中…')
                    else if (groups == null)
                      const Text('未能确认结果，请联网刷新核对后再操作')
                    else if (groups.isEmpty)
                      const Text('暂无可核对的关系')
                    else ...[
                      SwitchListTile(
                        title: const Text('显示共同账明细'),
                        value: visible,
                        onChanged: (v) => setState(() => visible = v),
                      ),
                      for (final g in groups) group(g),
                    ],
                  ],
                ),
              ),
      );
    },
  );
}
