part of 'timeline.dart';

enum ArchiveTool {
  firsts('人生第一次', Icons.star_outline, Leaf.ochre),
  stories('同一天的两种讲法', Icons.star_outline, Leaf.lake),
  memories('往事归档', Icons.folder_open_rounded, Leaf.green),
  anniversaries('纪念日归档', Icons.cake_outlined, Leaf.clay),
  export('导出预览', Icons.file_download_outlined, Leaf.ochre),
  duplicates('重复与相似影像', Icons.photo_library_outlined, Leaf.lake),
  large('大文件与低频资料', Icons.folder_outlined, Leaf.ochre),
  trash('回收站', Icons.delete_outline, Leaf.soft);

  const ArchiveTool(this.label, this.icon, this.color);
  final String label;
  final IconData icon;
  final Color color;
}

typedef ArchiveReader = Future<Map<String, dynamic>?> Function(String);

enum _Filter { person, year }

String _month(DateTime d) => '${d.year} 年 ${d.month} 月';
String _weekday(DateTime d) => '周${'一二三四五六日'[d.weekday - 1]}';

Map<String, String> _people(List<Moment> items) {
  final labels = {
    for (final e in items) ...{e.person: e.label, ...e.tags},
  };
  final names = journalLabels(labels);
  final seen = <String>{}, repeats = <String>{};
  for (final label in labels.values) {
    if (!seen.add(label)) repeats.add(label);
  }
  return {
    for (final e in labels.entries)
      e.key: repeats.contains(e.value) ? names[e.key]! : e.value,
  };
}

class ArchiveBrowser extends StatefulWidget {
  const ArchiveBrowser({
    super.key,
    required this.items,
    required this.status,
    required this.onOpen,
    required this.onRefresh,
    this.onRead,
  });
  final List<Moment> items;
  final String status;
  final ValueChanged<ArchiveTool> onOpen;
  final Future<void> Function() onRefresh;
  final ArchiveReader? onRead;

  @override
  State<ArchiveBrowser> createState() => _ArchiveBrowserState();
}

class _ArchiveBrowserState extends State<ArchiveBrowser> {
  String? person, year;
  _Filter? expanded;
  final search = TextEditingController();
  bool searching = false;

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void reset() {
    search.clear();
    searching = false;
    person = year = null;
    expanded = null;
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final people = _people(items);
    final years = {
      for (final item in items)
        if (item.day.length >= 4)
          item.day.substring(0, 4): '${item.day.substring(0, 4)} 年',
    };
    // A source can disappear while the archive is open.
    if (people.length < 2 || !people.containsKey(person)) person = null;
    if (years.length < 2 || !years.containsKey(year)) year = null;
    if ((expanded == _Filter.person && people.length < 2) ||
        (expanded == _Filter.year && years.length < 2)) {
      expanded = null;
    }
    final query = search.text.trim().toLowerCase();
    final days = <String, List<Moment>>{};
    final totals = <String, int>{};
    for (final e in items) {
      if (person != null && e.person != person && !e.tags.containsKey(person)) {
        continue;
      }
      if (year != null && !e.day.startsWith(year!)) continue;
      if (query.isNotEmpty &&
          ![
            e.title,
            e.kind,
            e.category,
            e.label,
            ...e.tags.values,
          ].any((s) => s.toLowerCase().contains(query))) {
        continue;
      }
      (days[e.day] ??= []).add(e);
      final month = e.day.length >= 7 ? e.day.substring(0, 7) : '';
      totals[month] = (totals[month] ?? 0) + 1;
    }
    final groups = days.entries.toList();
    final filtered = person != null || year != null || query.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: searching ? 64 : null,
        title: searching
            ? ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: TextField(
                  controller: search,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  style: Leaf.caption.copyWith(fontSize: 16, color: Leaf.ink),
                  cursorColor: Leaf.green,
                  decoration: const InputDecoration(
                    hintText: '搜索标题、分类或人物',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    prefixIcon: Icon(Icons.search, size: 19),
                    prefixIconConstraints: BoxConstraints(minWidth: 36),
                    border: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    enabledBorder: InputBorder.none,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              )
            : const Text('人生档案库'),
        actions: [
          IconButton(
            tooltip: searching ? '关闭搜索' : '搜索档案',
            icon: Icon(searching ? Icons.close : Icons.search),
            onPressed: () => setState(() {
              expanded = null;
              searching = !searching;
              search.clear();
            }),
          ),
          if (!searching)
            IconButton(
              tooltip: '重新核对',
              icon: const Icon(Icons.refresh),
              onPressed: widget.onRefresh,
            ),
        ],
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: ListView.builder(
            key: ValueKey((year, person, query, searching)),
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            itemCount: 1 + groups.length,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Column(
                  children: [
                    if (!searching)
                      _Overview(
                        filtered
                            ? [for (final group in groups) ...group.value]
                            : items,
                        widget.onOpen,
                        filtered,
                      ),
                    if (widget.status.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: Text(widget.status, style: Leaf.caption),
                      ),
                    if (years.length > 1 || people.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: _filters(years, people),
                      ),
                    if (groups.isEmpty &&
                        (widget.status.isEmpty || items.isNotEmpty))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 52),
                        child: Column(
                          children: [
                            Icon(
                              filtered
                                  ? Icons.search_off_rounded
                                  : Icons.auto_stories_outlined,
                              color: Leaf.green,
                              size: 38,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              filtered ? '没有匹配的档案' : '还没有可回看的记录',
                              style: Leaf.title,
                            ),
                            if (filtered)
                              TextButton(
                                onPressed: () => setState(reset),
                                child: const Text('清除筛选'),
                              )
                            else
                              const Text(
                                '日记、照片和纪念日会按时间收在这里。',
                                style: Leaf.caption,
                                textAlign: TextAlign.center,
                              ),
                          ],
                        ),
                      ),
                  ],
                );
              }
              final group = groups[index - 1];
              final d = DateTime.tryParse(group.key);
              final key = d == null ? '' : group.key.substring(0, 7);
              final first =
                  index == 1 ||
                  key.isEmpty ||
                  !groups[index - 2].key.startsWith(key);
              return Column(
                children: [
                  if (first)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(2, 22, 4, 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              d == null ? '日期待核对' : _month(d),
                              style: Leaf.title,
                            ),
                          ),
                          Text('${totals[key]} 条', style: Leaf.caption),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (d != null) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 9),
                            child: Column(
                              children: [
                                Text(
                                  d.day.toString().padLeft(2, '0'),
                                  style: Leaf.title.copyWith(
                                    fontSize: 23,
                                    height: 1.15,
                                    color: Leaf.green,
                                  ),
                                ),
                                Text(
                                  _weekday(d),
                                  style: Leaf.caption.copyWith(fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Surface(
                            padding: 0,
                            child: Column(
                              children: [
                                for (final (i, e) in group.value.indexed) ...[
                                  if (i > 0)
                                    const Divider(
                                      indent: 62,
                                      endIndent: 14,
                                      height: 1,
                                      color: Leaf.line,
                                    ),
                                  _ArchiveRow(e, people, widget.onRead),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _filters(Map<String, String> years, Map<String, String> people) {
    final byYear = expanded == _Filter.year;
    final options = byYear ? years : people;
    final selected = byYear ? year : person;
    void toggle(_Filter f) =>
        setState(() => expanded = expanded == f ? null : f);
    final name = people[person] ?? '全部人物';
    return Surface(
      padding: 4,
      child: Column(
        children: [
          Row(
            children: [
              if (years.length > 1)
                MomentFilterButton(
                  key: const ValueKey('archive-year'),
                  tooltip: '按年份',
                  expanded: expanded == _Filter.year,
                  icon: Icons.calendar_today_outlined,
                  label: years[year] ?? '全部年份',
                  highlighted: year != null || expanded == _Filter.year,
                  onTap: () => toggle(_Filter.year),
                ),
              if (years.length > 1 && people.length > 1)
                Container(width: 1, height: 20, color: Leaf.line),
              if (people.length > 1)
                MomentFilterButton(
                  key: const ValueKey('archive-person'),
                  tooltip: person == null ? '按人物' : name,
                  expanded: expanded == _Filter.person,
                  icon: Icons.people_outline_rounded,
                  label: name.characters.length <= 7
                      ? name
                      : '${name.characters.take(6)}…',
                  highlighted: person != null || expanded == _Filter.person,
                  onTap: () => toggle(_Filter.person),
                ),
            ],
          ),
          if (expanded != null) ...[
            const Divider(height: 1, color: Leaf.line),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 244),
              child: ListView(
                shrinkWrap: true,
                primary: false,
                children: [
                  for (final id in [null, ...options.keys])
                    ListTile(
                      title: Text(
                        id == null ? (byYear ? '全部年份' : '全部人物') : options[id]!,
                      ),
                      trailing: id == selected
                          ? const Icon(Icons.check, color: Leaf.green)
                          : null,
                      onTap: () => setState(() {
                        if (byYear) {
                          year = id;
                        } else {
                          person = id;
                        }
                        expanded = null;
                      }),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview(this.items, this.onOpen, this.filtered);
  final bool filtered;
  final List<Moment> items;
  final ValueChanged<ArchiveTool> onOpen;

  String get period {
    final dates = items
        .map((e) => DateTime.tryParse(e.day))
        .whereType<DateTime>();
    if (dates.isEmpty) {
      return filtered ? '当前筛选范围' : '按时间回看生活点滴';
    }
    final start = dates.last, end = dates.first;
    if (start == end) return '${_month(start)} ${start.day} 日';
    if (start.year == end.year && start.month == end.month) {
      return '${_month(start)} ${start.day} 日至 ${end.day} 日';
    }
    return '${_month(start)} — ${_month(end)}';
  }

  @override
  Widget build(BuildContext context) => Surface(
    padding: 0,
    child: Column(
      children: [
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(colors: [Leaf.mint, Color(0xfffbf6e6)]),
          ),
          padding: const EdgeInsets.fromLTRB(19, 6, 6, 6),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${items.length}',
                            style: Leaf.title.copyWith(
                              fontSize: 32,
                              height: 1.3,
                              color: Leaf.green,
                            ),
                          ),
                          TextSpan(
                            text: filtered ? ' 条匹配记录' : ' 条记录',
                            style: Leaf.title.copyWith(fontSize: 17),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(period, style: Leaf.caption.copyWith(fontSize: 13)),
                  ],
                ),
              ),
              Image.asset(
                'assets/journal.png',
                height: 98,
                width: MediaQuery.sizeOf(context).width * .29,
                excludeFromSemantics: true,
              ),
            ],
          ),
        ),
        LayoutBuilder(
          builder: (context, box) => Wrap(
            children: [
              for (final tool in ArchiveTool.values)
                if (tool != ArchiveTool.trash || !serverRecordsEnabled)
                  SizedBox(
                    width: box.maxWidth / (box.maxWidth < 300 ? 2 : 3),
                    child: InkWell(
                      onTap: () => onOpen(tool),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 14,
                          horizontal: 2,
                        ),
                        child: Column(
                          children: [
                            Icon(tool.icon, color: tool.color, size: 23),
                            const SizedBox(height: 5),
                            Text(
                              tool.label,
                              style: Leaf.caption.copyWith(
                                color: Leaf.ink,
                                fontWeight: FontWeight.w600,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ],
    ),
  );
}
