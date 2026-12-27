import 'package:material_ui/material_ui.dart';

import 'goal.dart';
import 'identity/data/identity_repository.dart';

class Goals extends StatefulWidget {
  const Goals(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<Goals> createState() => _GoalsState();
}

class _GoalsState extends State<Goals> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision;
  final family = IdentityRepository.receiptScope;
  late final revision = session.value, scope = family.value;
  final title = TextEditingController(), progress = TextEditingController();
  List<Goal>? items;
  int epoch = 0;
  bool failed = false, editing = false, locked = false;
  int? index;
  String category = '练习';
  @override
  void initState() {
    super.initState();
    session.addListener(lock);
    family.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    load();
  }

  void clear() {
    epoch++;
    items = null;
    editing = false;
    index = null;
    category = '练习';
    title.clear();
    progress.clear();
  }

  void lock() => setState(() {
    locked = true;
    clear();
  });
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!locked) load();
    } else {
      setState(clear);
    }
  }

  @override
  void dispose() {
    session.removeListener(lock);
    family.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    title.dispose();
    progress.dispose();
    super.dispose();
  }

  Future<void> load([List<Goal>? save]) async {
    final before = items;
    setState(() {
      clear();
      failed = false;
    });
    final ticket = epoch;
    try {
      final data = await widget.repo.personalGoals(
        widget.owner,
        revision,
        scope,
        previous: before,
        save: save,
      );
      if (mounted && ticket == epoch) setState(() => items = data);
    } catch (_) {
      if (mounted && ticket == epoch) setState(() => failed = true);
    }
  }

  void edit([int? i]) {
    final goal = i == null ? null : items![i];
    setState(() {
      editing = true;
      index = i;
      title.text = goal?.title ?? '';
      progress.text = goal?.progress ?? '';
      category = goal?.category ?? '练习';
    });
  }

  void save() {
    final list = [...items!];
    final i = index;
    final name = title.text.trim(), detail = progress.text.trim();
    if (i == null) {
      list.add(Goal(name, category, detail, '进行中').identified());
    } else {
      list[i] = list[i].edit(name, category, detail);
    }
    load(list);
  }

  Widget card(int i, Goal g) {
    Widget change(String label, String status) => TextButton(
      onPressed: () => load([...items!]..[i] = g.withStatus(status)),
      child: Text(label),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${g.category} · ${g.status}'),
            Text(g.title, style: Theme.of(context).textTheme.titleLarge),
            Text(g.progress.isEmpty ? '还没有记录进展' : g.progress),
            Wrap(
              children: [
                TextButton(onPressed: () => edit(i), child: const Text('修改')),
                if (g.status == '进行中')
                  change('暂停', '已暂停')
                else
                  change(g.status == '已暂停' ? '继续' : '重新开始', '进行中'),
                if (g.status != '已完成') change('完成目标', '已完成'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('我的目标')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('仅本人在这台设备查看。不会通知家人，也不会加入待办。'),
        const SizedBox(height: 16),
        if (locked)
          const Text('视角已变化，请返回后重新打开。')
        else if (failed)
          TextButton(onPressed: () => load(), child: const Text('未能核对目标，重新读取'))
        else if (items == null)
          const Center(child: CircularProgressIndicator())
        else if (editing) ...[
          Wrap(
            spacing: 8,
            children: [
              for (final c in ['练习', '愿望清单', '生活', '其他'])
                ChoiceChip(
                  label: Text(c),
                  selected: c == category,
                  onSelected: (_) => setState(() => category = c),
                ),
            ],
          ),
          TextField(
            controller: title,
            maxLength: 60,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '目标名称'),
          ),
          TextField(
            controller: progress,
            maxLength: 240,
            maxLines: 3,
            decoration: const InputDecoration(labelText: '进展（选填）'),
          ),
          FilledButton(
            onPressed: title.text.trim().isEmpty ? null : save,
            child: const Text('保存目标'),
          ),
          TextButton(onPressed: () => load(), child: const Text('取消')),
        ] else ...[
          FilledButton(onPressed: () => edit(), child: const Text('添加目标')),
          for (final e in items!.asMap().entries) card(e.key, e.value),
        ],
      ],
    ),
  );
}
