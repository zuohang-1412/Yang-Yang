import 'package:material_ui/material_ui.dart';

import 'goal.dart';
import 'identity/data/identity_repository.dart';

class Goals extends StatefulWidget {
  const Goals(this.repo, this.owner, {super.key}) : activity = null;
  const Goals.compare(
    this.repo,
    this.owner,
    this.activity, {
    required super.key,
  });
  final (int, int)? activity;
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
  final from = TextEditingController(), to = TextEditingController();
  bool scheduling = false;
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
    if (widget.activity == null) load();
  }

  void clear() {
    from.clear();
    to.clear();
    scheduling = false;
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
      if (!locked && widget.activity == null) load();
    } else {
      setState(clear);
    }
  }

  @override
  void dispose() {
    session.removeListener(lock);
    family.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    from.dispose();
    to.dispose();
    title.dispose();
    progress.dispose();
    super.dispose();
  }

  Future<void> load([List<Goal>? save]) async {
    final before = items;
    final selected = widget.activity == null ? null : index;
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
      if (mounted && ticket == epoch) {
        setState(() {
          items = data;
          if (selected != null &&
              selected < data.length &&
              before![selected].id == data[selected].id) {
            index = selected;
          }
        });
      }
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

  void arrange(int i, Goal g) {
    final activity = widget.activity;
    final start = g.start < g.end
        ? g.start
        : activity?.$1 ?? DateTime.now().millisecondsSinceEpoch;
    from.text = goalStamp(start);
    to.text = goalStamp(g.start < g.end ? g.end : start + 3600000);
    setState(() {
      scheduling = true;
      index = i;
    });
  }

  Widget schedule(int i, Goal g) {
    final a = goalTime(from.text), b = goalTime(to.text);
    final valid = a != null && b != null && a < b;
    return Column(
      children: [
        Text(g.title),
        const Text('北京时间 · 年-月-日 时:分，例如 2027-05-01 09:00'),
        for (final field in [from, to])
          TextField(
            controller: field,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: field == from ? '开始时间' : '结束时间',
            ),
          ),
        if (!valid) const Text('请核对格式，结束须晚于开始'),
        FilledButton(
          onPressed: valid
              ? () => load([...items!]..[i] = g.plan(a, b, g.remind))
              : null,
          child: const Text('保存私人时段'),
        ),
        TextButton(onPressed: () => load(), child: const Text('取消调整')),
      ],
    );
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
            if (g.start < g.end) ...[
              Text('${goalStamp(g.start)} 至 ${goalStamp(g.end)}'),
              if (widget.activity != null)
                Text(
                  g.overlaps(widget.activity!.$1, widget.activity!.$2)
                      ? '与活动时段重叠'
                      : '与活动时段不重叠',
                ),
              if (g.due(DateTime.now().millisecondsSinceEpoch))
                const Text('到了安排的时间'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('目标提醒'),
                subtitle: const Text('仅在安排时段打开目标页时提示，不发通知'),
                value: g.remind,
                onChanged: (v) =>
                    load([...items!]..[i] = g.plan(g.start, g.end, v)),
              ),
            ],
            Wrap(
              children: [
                TextButton(
                  onPressed: () => arrange(i, g),
                  child: Text(g.start < g.end ? '手动调整时间' : '安排时间'),
                ),
                if (widget.activity == null) ...[
                  TextButton(onPressed: () => edit(i), child: const Text('修改')),
                  if (g.status == '进行中')
                    change('暂停', '已暂停')
                  else
                    change(g.status == '已暂停' ? '继续' : '重新开始', '进行中'),
                  if (g.status != '已完成') change('完成目标', '已完成'),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.activity != null) {
      if (locked) return const Text('视角已变化，请重新核对');
      if (items == null) {
        return TextButton(
          onPressed: () => load(),
          child: Text(failed ? '重试核对本人目标' : '仅本机对照我的目标'),
        );
      }
      if (scheduling) return schedule(index!, items![index!]);
      return Column(
        children: [
          const Text('仅本人可见 · 邀请只包含露营安排'),
          if (items!.isEmpty) const Text('请先在我的一天添加目标'),
          for (final e in items!.asMap().entries)
            if (index == e.key)
              card(e.key, e.value)
            else
              TextButton(
                onPressed: () => setState(() => index = e.key),
                child: Text('对照 · ${e.value.title}'),
              ),
          TextButton(
            onPressed: () => setState(clear),
            child: const Text('收起私人目标'),
          ),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('我的目标')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('仅本人在这台设备查看。不会通知家人，也不会加入待办。'),
          const SizedBox(height: 16),
          if (locked)
            const Text('视角已变化，请返回后重新打开。')
          else if (failed)
            TextButton(
              onPressed: () => load(),
              child: const Text('未能核对目标，重新读取'),
            )
          else if (items == null)
            const Center(child: CircularProgressIndicator())
          else if (scheduling)
            schedule(index!, items![index!])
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
            const Text('对照家庭活动时，在待办的「一起安排周末」选择露营和时间。'),
            FilledButton(onPressed: () => edit(), child: const Text('添加目标')),
            for (final e in items!.asMap().entries) card(e.key, e.value),
          ],
        ],
      ),
    );
  }
}
