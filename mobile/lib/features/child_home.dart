import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

class ChildHome extends StatefulWidget {
  const ChildHome(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<ChildHome> createState() => _ChildHomeState();
}

class _ChildHomeState extends State<ChildHome> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  int generation = 0;
  Map<LetterChild, HomeChoice> rows = {};
  LetterChild? selected;
  bool custom = false;
  final drafts = <LetterChild, String>{};
  List<CustomEvent> events = [];
  bool settings = false, foreground = true;
  bool busy = false, failed = false;

  @override
  void initState() {
    super.initState();
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    WidgetsBinding.instance.addObserver(this);
    load(generation);
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load(generation);
  }

  void clear() {
    generation++;
    setState(() {
      settings = busy = failed = false;
      rows = {};
      events = [];
      drafts.clear();
      custom = false;
      selected = null;
    });
  }

  Future<void> load(
    int rendered, {
    bool edit = false,
    bool records = false,
    CustomAppend? append,
    LetterChild? child,
    HomeChoice? expected,
    HomeEntry? entry,
  }) async {
    if (!mounted ||
        !foreground ||
        busy ||
        rendered != generation ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final ticket = ++generation;
    bool active() =>
        mounted &&
        ticket == generation &&
        revision == IdentityRepository.sessionRevision.value;
    setState(() {
      busy = true;
      failed = false;
      rows = {};
      events = [];
      if (!records) drafts.clear();
      selected = null;
      settings = edit;
      custom = records;
    });
    try {
      if (entry != null) {
        await widget.repo.homeChoice(
          widget.owner,
          revision,
          child!,
          active: active,
          expected: expected!,
          choose: entry,
        );
        if (!active()) return;
      }
      final next = await widget.repo.homeChoices(
        widget.owner,
        revision,
        settings: edit || records,
      );
      if (!active()) return;
      final history = records && child != null
          ? await widget.repo.customEvents(
              widget.owner,
              revision,
              child,
              active: active,
              append: append,
            )
          : <CustomEvent>[];
      if (active()) {
        setState(() {
          drafts.removeWhere((key, _) => !next.containsKey(key));
          if (append?.create == true) drafts.remove(child);
          events = history;
          rows = next;
          selected = next.containsKey(child) ? child : null;
          busy = false;
        });
      }
    } catch (_) {
      if (active()) {
        clear();
        setState(() => failed = true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = selected;
    final before = rows[child];
    final ticket = generation;
    final editing = settings;
    final recording = custom;
    final names = events.map((e) => e.name).toSet();
    final version = events.length;
    void record(String name, bool create) {
      if (!mounted || ticket != generation || child == null) return;
      if (create &&
          (name.isEmpty ||
              names.contains(name) ||
              const {'阅读', '喂养'}.contains(name))) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请填写新名称，已有类别可直接使用。')));
        return;
      }
      load(
        ticket,
        records: true,
        child: child,
        append: (name: name, create: create, version: version),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in rows.entries)
          if (row.value.entry case final entry?)
            ListTile(
              leading: Icon(
                entry == HomeEntry.reading ? Icons.menu_book : Icons.restaurant,
              ),
              title: Text(
                entry == HomeEntry.reading ? '首页入口 · 阅读' : '首页入口 · 喂养',
              ),
              subtitle: Text('${row.key.label}\n已保留入口，记录功能尚未开放。'),
            ),
        TextButton.icon(
          onPressed: busy ? null : () => load(ticket, edit: !editing),
          icon: const Icon(Icons.tune),
          label: Text(editing ? '收起设置' : '按人选择首页'),
        ),
        TextButton.icon(
          onPressed: busy ? null : () => load(ticket, records: !recording),
          icon: const Icon(Icons.add_circle_outline),
          label: Text(recording ? '收起常用记录' : '常用记录'),
        ),
        if (busy && (editing || recording))
          const LinearProgressIndicator()
        else if (failed)
          const Text('无法确认权限或选择有变化，请联网重新选择档案。')
        else if ((editing || recording) && !busy) ...[
          Text(
            recording
                ? '仅本人在本机可见。切换孩子可保留草稿，收起后清空。'
                : '仅在本机为自己设置。切换入口不会改变家人的首页或权限。',
          ),
          if (rows.isEmpty) const Text('暂无可代管的未绑定孩子档案'),
          for (final item in rows.keys)
            OutlinedButton(
              onPressed: () =>
                  load(ticket, edit: editing, records: recording, child: item),
              child: Text(item.label),
            ),
          if (recording && child != null) ...[
            Text('正在记录 · ${child.label}'),
            Wrap(
              spacing: 8,
              children: [
                for (final name in names)
                  ActionChip(
                    label: Text('记一次 · $name'),
                    onPressed: () => record(name, false),
                  ),
              ],
            ),
            TextFormField(
              initialValue: drafts[child],
              key: ValueKey(ticket),
              maxLength: 20,
              decoration: const InputDecoration(
                labelText: '新类别名称',
                hintText: '例如洗澡',
              ),
              onChanged: (value) {
                if (ticket == generation) drafts[child] = value;
              },
            ),
            FilledButton(
              onPressed: () => record((drafts[child] ?? '').trim(), true),
              child: const Text('新建并记一次'),
            ),
            for (var i = version - 1; i >= 0; i--)
              Text(
                '第 ${i + 1} 次 · ${events[i].name} · ${events[i].time.toString().substring(0, 19)}',
              ),
          ],
          if (editing && child != null && before != null) ...[
            Text(
              '正在设置 · ${child.label}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final entry in HomeEntry.values)
                  ChoiceChip(
                    label: Text(entry == HomeEntry.reading ? '阅读' : '喂养'),
                    selected: before.entry == entry,
                    onSelected: (_) => load(
                      ticket,
                      edit: true,
                      child: child,
                      expected: before,
                      entry: entry,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
