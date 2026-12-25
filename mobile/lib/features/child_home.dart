import 'medication.dart';
import 'bowel.dart';
import 'sleep.dart';
import 'feeding.dart';

import 'package:material_ui/material_ui.dart';

import 'diary.dart';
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
  PersonalLinks? links;
  bool adjusting = false;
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
      links = null;
      adjusting = false;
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
    bool adjust = false,
    bool hidden = false,
    bool? mood,
    bool? anniversary,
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
      adjusting = adjust;
      settings = edit;
      custom = records;
    });
    try {
      final personal = await widget.repo.personalLinks(
        widget.owner,
        revision,
        active: active,
        expected: mood != null || anniversary != null ? links : null,
        mood: mood,
        anniversary: anniversary,
      );
      if (!active()) return;
      setState(() => links = personal);
      if (entry != null) {
        await widget.repo.homeChoice(
          widget.owner,
          revision,
          child!,
          active: active,
          expected: expected!,
          choose: entry,
          hidden: hidden,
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
        final personal = links;
        clear();
        setState(() {
          failed = true;
          links = personal;
          adjusting = adjust;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = selected;
    final before = rows[child];
    final ticket = generation;
    final personal = links;
    void open(DiaryView view) {
      if (!mounted ||
          busy ||
          generation != ticket ||
          revision != IdentityRepository.sessionRevision.value ||
          !ModalRoute.of(context)!.isCurrent) {
        return;
      }
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => Diary(initialView: view)));
    }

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
        if (personal != null) ...[
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              if (personal.mood)
                ActionChip(
                  label: const Text('心情'),
                  onPressed: () => open(DiaryView.write),
                ),
              if (personal.anniversary)
                ActionChip(
                  label: const Text('纪念日'),
                  onPressed: () => open(DiaryView.anniversaries),
                ),
            ],
          ),
          TextButton.icon(
            icon: const Icon(Icons.tune),
            onPressed: busy ? null : () => load(ticket, adjust: !adjusting),
            label: Text(adjusting ? '完成调整' : '调整常用入口'),
          ),
          if (adjusting) ...[
            const Text('个人入口仅自己在本机可见。心情写入私人日记。隐藏入口会保留原选择和历史。'),
            Wrap(
              spacing: 8,
              children: [
                FilterChip(
                  label: const Text('显示心情'),
                  selected: personal.mood,
                  onSelected: busy
                      ? null
                      : (v) => load(ticket, adjust: true, mood: v),
                ),
                FilterChip(
                  label: const Text('显示纪念日'),
                  selected: personal.anniversary,
                  onSelected: busy
                      ? null
                      : (v) => load(ticket, adjust: true, anniversary: v),
                ),
              ],
            ),
            for (final item in rows.entries)
              if (item.value.entry case final choice?)
                SwitchListTile(
                  title: Text(choice == HomeEntry.reading ? '显示阅读' : '显示喂养'),
                  subtitle: Text(item.key.label),
                  value: !item.value.hidden,
                  onChanged: (v) => load(
                    ticket,
                    adjust: true,
                    child: item.key,
                    expected: item.value,
                    entry: choice,
                    hidden: !v,
                  ),
                ),
          ],
        ],
        for (final row in rows.entries)
          if (!row.value.hidden)
            if (row.value.entry case final entry?)
              ListTile(
                leading: Icon(
                  entry == HomeEntry.reading
                      ? Icons.menu_book
                      : Icons.restaurant,
                ),
                title: Text(
                  entry == HomeEntry.reading ? '首页入口 · 阅读' : '首页入口 · 喂养',
                ),
                onTap: entry == HomeEntry.feeding
                    ? () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => FeedingPage(
                            widget.repo,
                            row.key.target,
                            row.key.label,
                          ),
                        ),
                      )
                    : null,
                subtitle: Text(
                  entry == HomeEntry.feeding
                      ? row.key.label
                      : '${row.key.label}\n已保留入口，记录功能尚未开放。',
                ),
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
                ? '自定义记录仅本人在本机可见。切换孩子可保留草稿，收起后清空。'
                : '仅在本机为自己设置。切换入口不会改变家人的首页或权限。',
          ),
          if (recording)
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MedicationPage(widget.repo, 'self', '本人'),
                ),
              ),
              child: const Text('本人 · 确认用药'),
            ),
          if (recording)
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => BowelPage(widget.repo, 'self', '本人'),
                ),
              ),
              child: const Text('本人 · 记录排便'),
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
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      FeedingPage(widget.repo, child.target, child.label),
                ),
              ),
              child: const Text('记录一次喂养（按授权共享）'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      SleepPage(widget.repo, child.target, child.label),
                ),
              ),
              child: const Text('记录入睡或醒来（按授权共享）'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      MedicationPage(widget.repo, child.target, child.label),
                ),
              ),
              child: const Text('确认用药'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      BowelPage(widget.repo, child.target, child.label),
                ),
              ),
              child: const Text('记录排便'),
            ),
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
