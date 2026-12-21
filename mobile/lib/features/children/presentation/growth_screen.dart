import 'package:yangyang/app/design.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../identity/data/identity_repository.dart';
import 'review_screen_state.dart';

class GrowthScreen extends ConsumerStatefulWidget {
  const GrowthScreen({super.key});
  @override
  ConsumerState<GrowthScreen> createState() => _GrowthState();
}

class _GrowthState extends ReviewScreenState<GrowthScreen, GrowthList> {
  @override
  String get readError => '无法核对代管权，请联网刷新。';
  @override
  String get submitError => '代管权可能已变化或网络中断。请刷新核对，未自动重发。';
  @override
  Future<GrowthList> readLatest() =>
      ref.read(identityProvider).authenticated((api, t) => api.myGrowth(t));
  static const labels = {'walk': '散步', 'read': '共读'};
  Future<void> record(GrowthCard card, String activity) async {
    if (!await confirm(
      (context) => AlertDialog(
        title: Text('记录${labels[activity]}？'),
        content: Text(
          '${card.family} · ${card.child}\n当前本家可见并可代记：${card.viewers}。不提供修改或下载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认记录'),
          ),
        ],
      ),
    )) {
      return;
    }
    await refresh(
      submit: () async {
        await ref
            .read(identityProvider)
            .authenticated(
              (api, t) => api.addGrowth(
                GrowthInput(ticket: card.ticket, activity: activity),
                t,
              ),
            );
        return '已记录';
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = details;
    return Scaffold(
      appBar: AppBar(
        title: const Text('本家成长代记'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Note(
              Icons.auto_stories_outlined,
              '代管权跟随孩子。交接后请刷新，新伴侣不会自动获得权限。每家仅显示本家最近 20 条。',
              title: '给孩子记一笔',
              tone: Leaf.ochre,
              tint: Leaf.cream,
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Image.asset(
                'assets/meadow.png',
                height: 136,
                fit: BoxFit.cover,
                excludeFromSemantics: true,
              ),
            ),
            const SizedBox(height: 16),
            if (busy) const LinearProgressIndicator(),
            if (message != null) Text(message!),
            if (data != null) ...[
              if (data.items.isEmpty) const Text('暂无可代记的孩子'),
              for (final c in data.items)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.family),
                        Text(
                          '${c.child} · ${c.shared ? "跨家统一代管" : "代管中"}',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final e in labels.entries)
                              OutlinedButton(
                                onPressed: () => record(c, e.key),
                                child: Text(e.value),
                              ),
                          ],
                        ),
                        for (final r in c.entries)
                          Text(
                            '${DateTime.parse(r.createdAt).toLocal().toString().substring(0, 16)}  ${labels[r.activity]}',
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
