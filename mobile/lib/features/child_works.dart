part of 'diary.dart';

Widget myProfile(IdentityRepository repo, String owner) =>
    _ChildWorks(repo, owner, const [], profile: true);

String _growthDay(HealthMoment moment) {
  for (final raw in [moment.occurred, moment.recorded]) {
    if (raw.length >= 10 && DateTime.tryParse(raw) != null) {
      return raw.substring(0, 10);
    }
  }
  return '日期未记录';
}

class _ChildWorks extends StatefulWidget {
  const _ChildWorks(
    this.repo,
    this.owner,
    this.entries, {
    this.profile = false,
    this.notes = false,
  });
  final bool profile, notes;
  final IdentityRepository repo;
  final String owner;
  final List<Map<String, dynamic>> entries;
  @override
  State<_ChildWorks> createState() => _ChildWorksState();
}

class _ChildWorksState extends State<_ChildWorks> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  String query = '';
  bool visible = true;
  WorkBoard? board;
  List<HealthMoment> growth = const [];
  List<Map<String, dynamic>> personal = const [];
  WorkCommand? retry;
  RecordUpdate? source;
  WorkReader? chosen;
  String message = '';
  bool busy = false;
  late bool expanded = widget.profile;
  Timer? timer;

  bool get current =>
      mounted && session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  void clear() {
    visible = false;
    query = '';
    expanded = widget.profile;
    epoch++;
    timer?.cancel();
    setState(() {
      source = null;
      retry = null;
      chosen = null;
      board = null;
      growth = const [];
      personal = const [];
      busy = false;
      message = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      clear();
    } else if (current) {
      visible = true;
      load();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load({String? record, WorkCommand? change}) async {
    if (!current || busy) return;
    timer?.cancel();
    final ticket = ++epoch;
    final selected = record == null
        ? null
        : personal.where((r) => r['id'] == record).firstOrNull;
    setState(() {
      busy = true;
      if (widget.notes) personal = const [];
      message = '';
      if (source != null) query = '';
      source = null;
      retry = null;
      chosen = null;
    });
    try {
      final result = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) =>
            change == null ? api.childWorks(t) : api.changeChildWork(change, t),
      );
      if (!current || ticket != epoch) return;
      if (widget.notes && record == null) {
        final rows = await diaryRows(widget.owner);
        if (!current || ticket != epoch) return;
        personal = rows
            .where((r) => matchesReadingNote(r, widget.owner, ''))
            .toList();
      }
      if (widget.profile) {
        final history = await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => api.healthTimeline(
            HealthSelection(owner: widget.owner, target: ''),
            t,
          ),
        );
        if (!current || ticket != epoch) return;
        final rows = await diaryRows(widget.owner);
        if (!current || ticket != epoch) return;
        growth = history.items
            .where((m) => m.category == '成长' && m.author.startsWith('记录人 '))
            .toList();
        personal = rows.where(eligible).toList();
      }
      final item = record == null
          ? null
          : await widget.repo.authenticatedOwner(
              widget.owner,
              (api, t) => api.readPrivateRecord(
                RecordKey(kind: 'diary', record: record),
                t,
              ),
            );
      if (!current || ticket != epoch) return;
      if (item != null) {
        final latest = jsonDecode(item.payload) as Map<String, dynamic>;
        if (!eligible(latest) ||
            (widget.notes &&
                (selected == null ||
                    !matchesReadingNote(latest, widget.owner, query) ||
                    latest['title'] != selected['title'] ||
                    latest['body'] != selected['body']))) {
          throw StateError('changed');
        }
      }
      setState(() {
        board = result;
        source = item;
        if (change != null) {
          message = change.reader.isEmpty
              ? '已撤回'
              : '已分享给${change.reader.single.nickname}';
        }
      });
      if ((widget.profile || widget.notes || result.received.isNotEmpty) &&
          item == null) {
        timer = Timer(const Duration(seconds: 10), () => load());
      }
    } catch (e) {
      if (!current || ticket != epoch) return;
      setState(() {
        query = '';
        board = null;
        growth = const [];
        personal = const [];
        if (change != null && e is ApiFailure && e.code == 'network') {
          retry = change;
        }
        message = switch (e) {
          ApiFailure(code: 'trusted_device_required') => '请先验证本机再查看作品',
          ApiFailure(code: 'life_share_active') => '这篇已有家庭分享，请先在时光详情中管理并停止分享。',
          _ => '未能确认分享状态，请刷新后重新核对。',
        };
      });
    } finally {
      if (current && ticket == epoch) setState(() => busy = false);
    }
  }

  bool eligible(Map<String, dynamic> row) => ownWrittenWork(row, widget.owner);

  @override
  Widget build(BuildContext context) {
    final b = board;
    final notes = widget.notes && visible && current && source == null
        ? personal
              .where((row) => matchesReadingNote(row, widget.owner, query))
              .toList()
        : const <Map<String, dynamic>>[];
    final grants = {
      for (final g in b?.sent ?? const <WorkCommand>[])
        if (g.reader.isNotEmpty) g.record: g,
    };
    final item = source;
    final data = item == null ? null : jsonDecode(item.payload) as Map;
    final sent = b?.sent.where((s) => s.record == item?.record).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.notes
              ? '我的摘记'
              : widget.profile
              ? '我的档案'
              : '作品分享',
        ),
        actions: [
          IconButton(
            tooltip: '刷新作品',
            onPressed: busy ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (message.isNotEmpty) Text(message),
            if (retry != null)
              TextButton(
                onPressed: () => load(change: retry),
                child: const Text('重试刚才的确认'),
              ),
            if (message == '请先验证本机再查看作品')
              TextButton(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute<void>(builder: (_) => const Devices()),
                  );
                  if (current) await load();
                },
                child: const Text('前往验证设备'),
              ),
            if (widget.notes &&
                current &&
                visible &&
                item == null &&
                (b != null || busy)) ...[
              TextField(
                key: const ValueKey('readingQuery'),
                enableSuggestions: false,
                autocorrect: false,
                enableIMEPersonalizedLearning: false,
                decoration: const InputDecoration(labelText: '搜索本人自写的标题和感想'),
                onChanged: (value) => setState(() => query = value),
              ),
              if (!busy && notes.isEmpty)
                const Text('没有匹配的摘记。新建日记时可勾选「记为读书笔记」。'),
              for (final row in notes)
                ListTile(
                  title: Text(row['title'] ?? '未命名读书笔记'),
                  subtitle: Text('${row["body"]}\n本人署名 · ${widget.owner}'),
                  trailing: busy || b == null
                      ? null
                      : grants.containsKey(row['id'])
                      ? TextButton(
                          onPressed: () => load(
                            change: WorkCommand(
                              record: row['id'],
                              version: grants[row['id']]!.version,
                              revision: grants[row['id']]!.revision,
                              reader: const [],
                            ),
                          ),
                          child: const Text('撤回分享'),
                        )
                      : b.readers.isEmpty
                      ? null
                      : TextButton(
                          onPressed: () => load(record: row['id']),
                          child: const Text('单篇预览'),
                        ),
                ),
            ],
            if (b != null && current && !busy)
              if (widget.profile) ...[
                OutlinedButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          FamilyPermissions(widget.repo, widget.owner),
                    ),
                  ),
                  child: const Text("核对家人仍能做的事"),
                ),
                if (b.assistance.isNotEmpty)
                  ExpansionTile(
                    initiallyExpanded: expanded,
                    onExpansionChanged: (value) => expanded = value,
                    title: const Text('家长协助范围'),
                    children: [
                      if (b.assistance.first.schoolAge)
                        const Text('7～13 岁登录后仍由家长协助。'),
                      for (final a in b.assistance)
                        ListTile(
                          title: Text('${a.home} · ${a.nickname}'),
                          subtitle: Text(
                            '${a.publicId} · ${a.role == "primary" ? "主要代管" : "共同代管"}',
                          ),
                        ),
                      const Text(
                        '基础资料 · 小名和出生日期在建档时填写。现在昵称由你自己改，家长不能在这里改生日、手机号或密码。',
                      ),
                      const Text(
                        '本家成长代记 · 家长可按权限记录散步、阅读、身高、体重、长牙、换牙和接种情况。代记单独保存在家庭里。',
                      ),
                      const Text(
                        '我的私人日记 · 代管不会让家长看到你的日记。撤回一篇分享后，你仍能读写，家长的代管权限不变。',
                      ),
                    ],
                  ),
                if (b.assistance.isEmpty) const Text('当前没有同家且有效的代管人'),
                const Text('获准查看的成长代记', style: Leaf.title),
                if (growth.isEmpty) const Text('暂无可查看的成长实测'),
                for (final m in growth)
                  ListTile(
                    title: Text(m.value),
                    subtitle: Text('${m.author} · ${_growthDay(m)}'),
                  ),
                const Divider(),
                const Text('本人文字日记', style: Leaf.title),
                if (personal.isEmpty) const Text('暂无本机本人文字日记'),
                for (final row in personal)
                  ListTile(
                    title: Text(row['title'] ?? '日记'),
                    subtitle: Text('${row["body"]}\n本人署名 · ${widget.owner}'),
                  ),
              ] else if (item != null && data != null) ...[
                const Text('预览我的作品', style: Leaf.title),
                if (data['title'] != null)
                  Text(data['title'], style: Leaf.title),
                Text(data['body']),
                const Divider(),
                const Text('只选一位家长。对方会看到你的名字、标题和正文。'),
                for (final r in b.readers)
                  ListTile(
                    title: Text(r.nickname),
                    subtitle: Text('${r.home} · ${r.publicId}'),
                    selected: r == chosen,
                    leading: Icon(
                      r == chosen
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    onTap: () => setState(() => chosen = r),
                  ),
                if (chosen != null)
                  Text('仅给 ${chosen!.nickname} · ${chosen!.publicId}'),
                FilledButton(
                  onPressed: chosen == null
                      ? null
                      : () => load(
                          change: WorkCommand(
                            record: item.record,
                            version: item.version,
                            revision: sent?.revision ?? 0,
                            reader: [chosen!],
                          ),
                        ),
                  child: const Text('确认分享这篇'),
                ),
                TextButton(onPressed: () => load(), child: const Text('取消预览')),
              ] else if (!widget.notes) ...[
                OutlinedButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => _Excerpts(widget.repo, widget.owner),
                    ),
                  ),
                  child: const Text('只分享一段近况'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => Interests(widget.repo, widget.owner),
                    ),
                  ),
                  child: const Text('兴趣档案'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => Envelopes(widget.repo, widget.owner),
                    ),
                  ),
                  child: const Text('未来信封'),
                ),
                const Text('收到的作品', style: Leaf.title),
                if (b.received.isEmpty) const Text('还没有收到作品'),
                for (final w in b.received)
                  ListTile(
                    title: Text(w.title),
                    subtitle: Text('${w.artist} · ${w.body}'),
                  ),
                if (b.readers.isNotEmpty ||
                    b.sent.any((s) => s.reader.isNotEmpty)) ...[
                  const Divider(),
                  const Text('我的文字作品', style: Leaf.title),
                  const Text('从自己的日记里挑一篇，例如读书笔记。其他记录仍然保密。换人前请先撤回。'),
                  for (final s in b.sent.where((s) => s.reader.isNotEmpty))
                    ListTile(
                      title: Text(
                        widget.entries
                                .where((e) => e['id'] == s.record)
                                .firstOrNull?['title'] ??
                            '已选作品',
                      ),
                      subtitle: Text(
                        '上次选择：${s.reader.single.nickname} · ${s.reader.single.publicId}',
                      ),
                      trailing: TextButton(
                        onPressed: () => load(
                          change: WorkCommand(
                            record: s.record,
                            version: s.version,
                            revision: s.revision,
                            reader: const [],
                          ),
                        ),
                        child: const Text('撤回分享'),
                      ),
                    ),
                  if (b.readers.isNotEmpty)
                    for (final row in widget.entries.where(eligible))
                      if (!b.sent.any(
                        (s) => s.record == row['id'] && s.reader.isNotEmpty,
                      ))
                        ListTile(
                          title: Text(
                            row['title'] ?? row['body'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => load(record: row['id']),
                        ),
                ],
              ],
          ],
        ),
      ),
    );
  }
}

bool ownWrittenWork(Map<String, dynamic> row, String owner) =>
    row['author'] == owner &&
    row['subject'] == '自己' &&
    (row['kind'] ?? '日记') == '日记' &&
    row['journalFamily'] == null &&
    row['trashedAt'] == null &&
    row['date'] != true &&
    row['journal'] != true &&
    row['memberKey'] == null &&
    row['photo'] == null &&
    row['video'] == null &&
    (row['recipients'] as List? ?? []).isEmpty &&
    (row['body'] as String? ?? '').trim().isNotEmpty;

bool matchesReadingNote(Map<String, dynamic> row, String owner, String query) {
  if (row['readingNote'] != true || !ownWrittenWork(row, owner)) return false;
  final term = query.trim().toLowerCase();
  return [
    row['title'],
    row['body'],
  ].whereType<String>().any((text) => text.toLowerCase().contains(term));
}
