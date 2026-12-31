part of 'feeding.dart';

class _Recipes extends StatefulWidget {
  const _Recipes(this.page);
  final _FeedingState page;
  @override
  State<_Recipes> createState() => _RecipesState();
}

class _RecipesState extends State<_Recipes> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  String age = '', texture = '', food = '';
  final keyword = TextEditingController();
  @override
  void dispose() {
    keyword.dispose();
    super.dispose();
  }

  Set<String>? marks;
  bool saving = false, failed = false;
  @override
  void initState() {
    super.initState();
    update();
  }

  Future<void> update([String? key]) async {
    final p = widget.page;
    if (saving || !p.live || p.history == null || p.denied) return;
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      final result = await p.widget.repo.recipeMarks(
        p.widget.target,
        p.revision,
        toggle: key,
      );
      if (mounted && p.live) setState(() => marks = result);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget mark(String label, BabyRecipe r) {
    final key = '$label/${r.version}/${r.path}';
    return FilterChip(
      label: Text(label),
      selected: marks?.contains(key) ?? false,
      onSelected: saving || marks == null || failed ? null : (_) => update(key),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final results = recipes.where((r) => r.accepts(age, food, texture));
    return ExpansionTile(
      maintainState: true,
      title: const Text('辅食食谱'),
      subtitle: const Text('本机收藏、已备餐均不计入尝试'),
      children: [
        const Text(
          '英国 NHS · 2026-12-31 摘编 v1。阶段按原页标注，份量为制作量。仅供参考，不判断个体适用性或过敏。',
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final a in recipes.map((r) => r.stage).toSet())
              FilterChip(
                label: Text(a),
                selected: a == age,
                onSelected: (v) => setState(() => age = v ? a : ''),
              ),
            for (final t in recipes.map((r) => r.texture).toSet())
              FilterChip(
                label: Text(t),
                selected: t == texture,
                onSelected: (v) => setState(() => texture = v ? t : ''),
              ),
          ],
        ),
        TextField(
          controller: keyword,
          decoration: const InputDecoration(labelText: '筛选食材（可留空）'),
          onChanged: (v) => setState(() => food = v),
        ),
        if (age.isNotEmpty || texture.isNotEmpty || food.isNotEmpty)
          TextButton(
            onPressed: () => setState(() {
              keyword.clear();
              age = texture = food = '';
            }),
            child: const Text('清空食谱筛选'),
          ),
        if (results.isEmpty) const Text('没有符合条件的做法，请取消部分筛选'),
        if (failed)
          TextButton(
            onPressed: () => update(),
            child: const Text('本机标记未确认，重新读取'),
          ),
        for (final r in results)
          ExpansionTile(
            key: ValueKey(r.path),
            title: Text(r.name),
            subtitle: Text('${r.stage} · ${r.texture} · ${r.foods}'),
            children: [
              Text(r.steps),
              SelectableText(r.source),
              Wrap(spacing: 8, children: [mark('收藏', r), mark('已备餐', r)]),
              const Text('吃过后在下方独立填写。只写实际吃下的食材，用顿号分隔。可在辅食名称注明参考版本。'),
            ],
          ),
      ],
    );
  }
}
