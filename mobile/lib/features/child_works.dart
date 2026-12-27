part of 'diary.dart';

class _ChildWorks extends StatefulWidget {
  const _ChildWorks(this.repo, this.owner, this.entries);
  final IdentityRepository repo;
  final String owner;
  final List<Map<String, dynamic>> entries;
  @override
  State<_ChildWorks> createState() => _ChildWorksState();
}

class _ChildWorksState extends State<_ChildWorks> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  WorkBoard? board;
  WorkCommand? retry;
  RecordUpdate? source;
  WorkReader? chosen;
  String message = '';
  bool busy = false;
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
    epoch++;
    timer?.cancel();
    setState(() {
      source = null;
      retry = null;
      chosen = null;
      board = null;
      busy = false;
      message = '';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      clear();
    } else if (current) {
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
    setState(() {
      busy = true;
      message = '';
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
      if (item != null && !eligible(jsonDecode(item.payload))) {
        throw StateError('changed');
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
      if (result.received.isNotEmpty && item == null) {
        timer = Timer(const Duration(seconds: 10), () => load());
      }
    } catch (e) {
      if (!current || ticket != epoch) return;
      setState(() {
        board = null;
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

  bool eligible(Map<String, dynamic> row) =>
      row['author'] == widget.owner &&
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

  @override
  Widget build(BuildContext context) {
    final b = board;
    final item = source;
    final data = item == null ? null : jsonDecode(item.payload) as Map;
    final sent = b?.sent.where((s) => s.record == item?.record).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('作品分享'),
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
            if (b != null && current && !busy)
              if (item != null && data != null) ...[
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
              ] else ...[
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
