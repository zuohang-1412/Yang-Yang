import 'children/presentation/growth_screen.dart';
import 'arrangement.dart';
import 'visit_timeline.dart';
import 'care_trends.dart';
import 'diaper_care.dart';
import 'medication.dart';
import 'bowel.dart';
import 'sleep.dart';
import 'feeding.dart';

import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'diary.dart';
import 'identity/data/identity_repository.dart';

enum ChildHomeMode { inline, pinned, preferences, records }

class ChildHomePage extends StatelessWidget {
  const ChildHomePage(this.repo, this.owner, {super.key, this.records = false});
  final IdentityRepository repo;
  final String owner;
  final bool records;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(records ? '常用记录' : '首页设置')),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Surface(
              child: ChildHome(
                repo,
                owner,
                mode: records
                    ? ChildHomeMode.records
                    : ChildHomeMode.preferences,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class ChildHome extends StatefulWidget {
  const ChildHome(
    this.repo,
    this.owner, {
    super.key,
    this.mode = ChildHomeMode.inline,
  });
  final ChildHomeMode mode;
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
    if (widget.mode == ChildHomeMode.preferences) {
      adjust = true;
      edit = true;
    } else if (widget.mode == ChildHomeMode.records) {
      records = true;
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

    final inline = widget.mode == ChildHomeMode.inline;
    final pinned = widget.mode == ChildHomeMode.pinned;
    final preferences = widget.mode == ChildHomeMode.preferences;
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
        if (personal != null &&
            (pinned || inline) &&
            (personal.mood || personal.anniversary))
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
        if (personal != null && (inline || preferences)) ...[
          if (inline)
            TextButton.icon(
              icon: const Icon(Icons.tune),
              onPressed: busy ? null : () => load(ticket, adjust: !adjusting),
              label: Text(adjusting ? '完成调整' : '调整常用入口'),
            ),
          if (adjusting) ...[
            if (preferences) ...[
              const Text('常用入口', style: Leaf.title),
              const SizedBox(height: 6),
              const Text('只调整本机首页。心情保存在私人日记里。', style: Leaf.caption),
              const SizedBox(height: 10),
            ] else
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
        if (inline || pinned)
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
                    pinned
                        ? (entry == HomeEntry.reading ? '阅读' : '喂养')
                        : (entry == HomeEntry.reading
                              ? '首页入口 · 阅读'
                              : '首页入口 · 喂养'),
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
                      : () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                GrowthScreen(readingTarget: row.key.target),
                          ),
                        ),
                  subtitle: Text(
                    entry == HomeEntry.feeding
                        ? row.key.label
                        : '${row.key.label}\n亲子共读 · 猜猜下一页',
                  ),
                ),
        if (inline) ...[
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
        ],
        if (busy && (editing || recording))
          const LinearProgressIndicator()
        else if (failed && !pinned)
          TextButton.icon(
            onPressed: () => load(ticket),
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('档案加载失败，点击重试'),
          )
        else if ((editing || recording) && !busy) ...[
          if (preferences) ...[
            const Divider(),
            const Text('孩子的常用入口', style: Leaf.title),
            const SizedBox(height: 6),
            const Text('选一个孩子，设置阅读或喂养入口。', style: Leaf.caption),
          ] else if (recording) ...[
            const Text('自定义记录仅自己可见。切换孩子会保留草稿，离开后清空。', style: Leaf.caption),
          ] else
            const Text('仅在本机为自己设置。切换入口不会改变家人的首页或权限。'),
          const SizedBox(height: 12),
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
                  builder: (_) =>
                      VisitTimeline(widget.repo, widget.owner, null),
                ),
              ),
              child: const Text('本人 · 症状与就诊'),
            ),
          if (recording)
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      ArrangementPage(widget.repo, widget.owner, null),
                ),
              ),
              child: const Text('本人 · 门诊与疫苗安排'),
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
          if (rows.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                inline ? '暂无可代管的未绑定孩子档案' : '暂无可选的孩子档案',
                style: Leaf.caption,
              ),
            ),
          for (final item in rows.keys)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                onPressed: () => load(
                  ticket,
                  edit: editing,
                  records: recording,
                  child: item,
                ),
                child: Text(item.label),
              ),
            ),
          if (recording && child != null) ...[
            Text('正在记录 · ${child.label}'),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      VisitTimeline(widget.repo, widget.owner, child),
                ),
              ),
              child: const Text('症状与就诊时间线'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      ArrangementPage(widget.repo, widget.owner, child),
                ),
              ),
              child: const Text('门诊与疫苗安排'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CareTrends(widget.repo, widget.owner, child),
                ),
              ),
              child: const Text('照护趋势'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => DiaperCare(widget.repo, widget.owner, child),
                ),
              ),
              child: const Text('换尿布与护理'),
            ),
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
