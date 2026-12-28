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
  ExcerptReview? review;
  List<LocalFamily>? homes;
  LocalFamily? home;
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
    review = null;
    homes = null;
    home = null;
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
    bool? showRecap,
    LocalFamily? family,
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
      if (showRecap != null) {
        if (showRecap && family == null) {
          final list = await call((api, t) => api.localFamilies(t));
          if (valid()) setState(() => homes = list.items);
          return;
        }
        final works = showRecap
            ? null
            : await call((api, t) => api.childWorks(t));
        if (!valid()) return;
        final data = await call(
          (api, t) => api.reviewExcerpts(
            ReviewScope(family: family?.familyId ?? ""),
            t,
          ),
        );
        if (!valid()) return;
        setState(() {
          choices = works;
          review = data;
          home = family;
        });
        ttl = Timer(const Duration(seconds: 20), () => load());
        return;
      }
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
          if (ownWrittenWork({
            ...data,
            'photo': null,
            'video': null,
          }, widget.owner)) {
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
  String who(WorkReader r) =>
      '${r.home} · ${r.family.substring(0, 8)} · ${r.nickname} · ${r.publicId}';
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
                  button(
                    message.isEmpty ? '确认撤回这段' : '重试同一次撤回',
                    () => load(withdraw: r),
                  ),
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
                ] else if (homes != null) ...[
                  const Text('选择回顾的家庭', style: Leaf.title),
                  if (homes!.isEmpty) const Text('暂无家庭'),
                  for (final h in homes!)
                    button(
                      '回顾 · ${h.name} · ${h.familyId.substring(0, 8)}',
                      () => load(showRecap: true, family: h),
                    ),
                ] else if (review != null && home != null) ...[
                  Text('${home!.name} · ${home!.familyId.substring(0, 8)}'),
                  const Text('家庭回顾', style: Leaf.title),
                  const Text('仅你收到且仍可读的近况。20 秒后自动关闭。'),
                  if (review!.recap.isEmpty) const Text('暂无可回顾的近况'),
                  for (final x in review!.recap)
                    ListTile(
                      title: Text(x.text),
                      subtitle: Text('${x.home} · ${x.artist}'),
                    ),
                  button('刷新回顾', () => load(showRecap: true, family: home)),
                  button('切换回顾家庭', () => load(showRecap: true)),
                ] else if (review != null) ...[
                  const Text('复核分享范围', style: Leaf.title),
                  const Text(
                    '每次只分享一段，不含附件。撤回后旧链接和家庭回顾都不能再读这次分享。已保存到外部的副本无法收回。',
                  ),
                  if (review!.history.isEmpty) const Text('尚未分享近况'),
                  for (final x in review!.history)
                    ListTile(
                      title: Text(x.text.isEmpty ? '原文已变化或不可用' : x.text),
                      subtitle: Text(
                        '${who(x.reader)}\n${x.active ? "本次仅此人可读" : "已失效（撤回或权限、原文变化）"}',
                      ),
                      trailing: x.active
                          ? button('撤回这段', () {
                              ttl?.cancel();
                              setState(
                                () => revoke = ExcerptSent(
                                  ticket: x.ticket,
                                  record: x.record,
                                  reader: x.reader,
                                  text: x.text,
                                ),
                              );
                            })
                          : null,
                    ),
                ] else if (b != null) ...[
                  button('复核分享范围', () => load(showRecap: false)),
                  button('家庭回顾', () => load(showRecap: true)),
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
                        () => setState(() {
                          message = '';
                          revoke = x;
                        }),
                      ),
                    ),
                  for (final x in entries)
                    button(
                      '从《${jsonDecode(x.payload)["title"] ?? "日记"}》选一段',
                      () => setState(() {
                        message = '';
                        selected = x;
                      }),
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
