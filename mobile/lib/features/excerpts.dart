part of 'diary.dart';

class _Excerpts extends StatefulWidget {
  const _Excerpts(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Excerpts> createState() => _ExcerptsState();
}

class _ExcerptsState extends State<_Excerpts> with WidgetsBindingObserver {
  final scope = IdentityRepository.receiptScope.value;
  final session = IdentityRepository.sessionRevision.value;
  int epoch = 0;
  bool busy = false;
  bool visible = true;
  Timer? ttl;
  WorkBoard? choices;
  ExcerptBoard? board;
  List<RecordUpdate> entries = [];
  RecordUpdate? selected;
  int? index;
  WorkReader? reader;
  ExcerptSend? preview;
  ExcerptSent? revoke;
  String? opened;
  String message = '';
  bool get current =>
      mounted &&
      visible &&
      scope == IdentityRepository.receiptScope.value &&
      session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void reset() {
    ttl?.cancel();
    choices = null;
    board = null;
    entries = [];
    selected = null;
    index = null;
    reader = null;
    preview = null;
    revoke = null;
    opened = null;
    message = '';
  }

  void clear() {
    visible = false;
    epoch++;
    setState(() {
      reset();
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      clear();
      return;
    }
    visible = true;
    if (current) load();
  }

  @override
  void dispose() {
    ttl?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    super.dispose();
  }

  Future<T> call<T>(Future<T> Function(ApiClient, String) f) =>
      widget.repo.authenticatedOwner(widget.owner, f);
  Future<void> load({
    ExcerptSend? send,
    ExcerptSent? withdraw,
    ExcerptInbox? open,
  }) async {
    if (!current || busy) return;
    final n = ++epoch;
    bool valid() => current && epoch == n;
    final previous = choices;
    setState(() {
      reset();
      busy = true;
    });
    try {
      if (send != null) await call((api, t) => api.sendExcerpt(send, t));
      if (!valid()) return;
      if (withdraw != null) {
        await call(
          (api, t) => api.revokeExcerpt(ExcerptKey(ticket: withdraw.ticket), t),
        );
      }
      if (!valid()) return;
      if (open != null) {
        final value = await call(
          (api, t) => api.openExcerpt(ExcerptKey(ticket: open.ticket), t),
        );
        if (!valid()) return;
        setState(() => opened = value.text);
        ttl = Timer(const Duration(seconds: 20), () => load());
        return;
      }
      final b = await call((api, t) => api.excerpts(t));
      if (!valid()) return;
      final c = await call((api, t) => api.childWorks(t));
      if (!valid()) return;
      final rows = <RecordUpdate>[];
      if (c.readers.isNotEmpty) {
        final stamps = await call((api, t) => api.privateRecordIndex(t));
        for (final stamp in stamps.items.where(
          (s) => s.kind == 'diary' && !s.deleted,
        )) {
          if (!valid()) return;
          final row = await call(
            (api, t) => api.readPrivateRecord(
              RecordKey(kind: 'diary', record: stamp.record),
              t,
            ),
          );
          if (!valid()) return;
          final data = jsonDecode(row.payload) as Map<String, dynamic>;
          if (_ownText({...data, 'photo': null, 'video': null}, widget.owner)) {
            rows.add(row);
          }
        }
      }
      if (!valid()) return;
      setState(() {
        board = b;
        choices = c;
        entries = rows;
        if (send != null) message = '已提交，请核对已分享列表';
        if (withdraw != null) message = '这段近况已撤回';
      });
    } catch (_) {
      if (valid()) {
        setState(() {
          message = '无法确认，请刷新核对原文和权限';
          choices = previous;
          preview = send;
          revoke = withdraw;
        });
      }
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Widget button(String label, VoidCallback? action) =>
      OutlinedButton(onPressed: action, child: Text(label));
  String who(WorkReader r) => '${r.home} · ${r.nickname} · ${r.publicId}';
  String warning(String record) {
    final other =
        choices?.sent
            .where((s) => s.record == record)
            .expand((s) => s.reader)
            .map(who)
            .join('、') ??
        '';
    return '${other.isEmpty ? "" : "另有全文授权给 $other。"}撤回这一段不会撤销其他分享，已另存的副本无法追回。';
  }

  @override
  Widget build(BuildContext context) {
    final b = board, c = choices, p = preview, r = revoke, item = selected;
    final parts = item == null
        ? <String>[]
        : (jsonDecode(item.payload)['body'] as String).split('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('只分享一段近况')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (current) ...[
                if (message.isNotEmpty) Text(message),
                if (busy)
                  const LinearProgressIndicator()
                else if (opened != null) ...[
                  Text(opened!),
                  button('关闭近况', () => load()),
                ] else if (p != null) ...[
                  const Text('对方看到的近况', style: Leaf.title),
                  Text(p.text),
                  Text('收件人：${who(p.reader)}'),
                  const Text('对方可看到你的署名。此处不发送标题、其他段落或附件。'),
                  Text(warning(p.record)),
                  button(
                    message.isEmpty ? '确认发送' : '重试同一次发送',
                    () => load(send: p),
                  ),
                  button('取消预览', () => load()),
                ] else if (r != null) ...[
                  Text(r.text),
                  Text(who(r.reader)),
                  Text(warning(r.record)),
                  button('确认撤回这段', () => load(withdraw: r)),
                  button('取消撤回', () => load()),
                ] else if (item != null && c != null) ...[
                  const Text('选一段，附件不会发出'),
                  for (final (i, line) in parts.indexed)
                    if (line.trim().isNotEmpty)
                      ListTile(
                        title: Text(line.trim()),
                        selected: i == index,
                        onTap: () => setState(() {
                          index = i;
                          reader = null;
                        }),
                      ),
                  if (index != null) ...[
                    const Text('选一位家人'),
                    for (final a in c.readers)
                      ListTile(
                        title: Text(who(a)),
                        selected: a == reader,
                        onTap: () => setState(() => reader = a),
                      ),
                    button(
                      '预览对方视角',
                      reader == null
                          ? null
                          : () => setState(
                              () => preview = ExcerptSend(
                                ticket: const Uuid().v4(),
                                record: item.record,
                                version: item.version,
                                paragraph: index!,
                                text: parts[index!].trim(),
                                reader: reader!,
                              ),
                            ),
                    ),
                  ],
                  button('取消选择', () => load()),
                ] else if (b != null) ...[
                  const Text('收到的近况', style: Leaf.title),
                  if (b.received.isEmpty) const Text('暂时没有近况'),
                  for (final x in b.received)
                    button('查看${x.artist}的近况', () => load(open: x)),
                  for (final x in b.sent)
                    ListTile(
                      title: Text(x.text),
                      subtitle: Text(who(x.reader)),
                      trailing: button(
                        '撤回这段',
                        () => setState(() => revoke = x),
                      ),
                    ),
                  for (final x in entries)
                    button(
                      '从《${jsonDecode(x.payload)["title"] ?? "日记"}》选一段',
                      () => setState(() => selected = x),
                    ),
                ],
                if (!busy) button('刷新近况', () => load()),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
