part of 'diary.dart';

final _updatesProvider = Provider((ref) {
  final service = _ForegroundUpdates(ref.watch(identityProvider));
  ref.onDispose(service.stop);
  return service;
});

class ForegroundHost extends ConsumerStatefulWidget {
  const ForegroundHost({
    required this.child,
    this.navigator,
    this.homeChannel = const MethodChannel('yangyang/home'),
    required this.unlocked,
    super.key,
  });
  final MethodChannel homeChannel;
  final GlobalKey<NavigatorState>? navigator;
  final Widget child;
  final bool Function() unlocked;
  @override
  ConsumerState<ForegroundHost> createState() => _HostState();
}

class _HostState extends ConsumerState<ForegroundHost>
    with WidgetsBindingObserver {
  MethodChannel get channel => widget.homeChannel;
  late final gate = WidgetGate((data) {
    if (!mounted) return;
    if (data.isEmpty || data['expires'] == 1) closeSummary();
    reveal();
    // One FIFO channel, both native handlers commit on the main thread.
    unawaited(
      channel.invokeMethod<void>('publish', data).catchError((Object _) {}),
    );
  });
  Timer? poll;
  bool reading = false;
  bool checking = false;
  int lifecycleRevision = 0;

  void reveal() {
    if (mounted && checking) setState(() => checking = false);
  }

  DateTime? next;
  Route<void>? opened;
  Set<String> ended = {};
  Set<String> shared = {};
  bool get ready =>
      mounted &&
      widget.unlocked() &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  String? pendingStock;
  bool checkingStock = false;
  Future<void> receiveStock() async {
    final nav = widget.navigator?.currentState;
    if (!ready || checkingStock || nav == null) return;
    checkingStock = true;
    final session = IdentityRepository.sessionRevision.value;
    bool current() =>
        ready && session == IdentityRepository.sessionRevision.value;
    try {
      final key =
          pendingStock ?? await clipChannel.invokeMethod<String>('takeCardKey');
      if (key == null || !current()) return;
      pendingStock = key;
      final repo = ref.read(identityProvider);
      final owner = await repo.diaryOwner();
      if (owner == null || !current()) return;
      final result = await localInventory(
        owner,
        () async => current() && await repo.diaryOwner() == owner && current(),
        omitPhotos: true,
        reminderKey: key,
      );
      if (!current()) return;
      pendingStock = null;
      for (final row in result.items) {
        for (final (i, b) in (row['batches'] as List).indexed) {
          final now = DateTime.now();
          final unitNotice = unitReminderDetail(owner, b, key, now);
          final notice = unitNotice ?? expiryNotice(b, now);
          if (notice == null) continue;
          final end = DateTime.parse(expiryEnd(b));
          final phase = stockDay(end).isAfter(stockDay(now)) ? 'soon' : 'end';
          if (unitNotice == null &&
              stockAlarmKey(owner, b['id'], phase) != key) {
            continue;
          }
          final route = MaterialPageRoute<void>(
            builder: (_) => ListenableBuilder(
              listenable: IdentityRepository.sessionRevision,
              builder: (_, _) =>
                  session != IdentityRepository.sessionRevision.value
                  ? const SizedBox.shrink()
                  : Scaffold(
                      appBar: AppBar(title: const Text('批次提醒')),
                      body: SafeArea(
                        child: ListView(
                          padding: const EdgeInsets.all(20),
                          children: [
                            Text("${row['name']} · 第${i + 1}批"),
                            Text(
                              "${b['bought']} 购入 · 剩 ${b['remaining']} ${row['unit']}",
                            ),
                            Text(notice),
                            if (unitNotice == null)
                              Text("包装到期日 ${b['expires']}"),
                            if (unitNotice == null)
                              for (final entry in b['openings'])
                                Text(
                                  "${entry['date']} 开封 · 开封期限至 ${effectiveExpiry(entry)}",
                                ),
                            const Text('打开时核对的余量，未自动扣减。'),
                          ],
                        ),
                      ),
                    ),
            ),
          );
          unawaited(nav.push(route));
          return;
        }
      }
    } catch (_) {
      // Retry interrupted reads only while this unlocked session is current.
    } finally {
      checkingStock = false;
    }
  }

  void changed() {
    pendingStock = null;
    ended = {};
    shared = {};
    gate.clear();
    unawaited(
      channel.invokeMethod<String>('take').catchError((Object _) => null),
    );
    next = null;
  }

  void closeSummary() {
    final route = opened;
    opened = null;
    if (route != null && route.isActive) {
      final nav = route.navigator!;
      nav.popUntil((candidate) => candidate == route || candidate.isFirst);
      if (route.isActive) nav.removeRoute(route);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    lifecycleRevision++;
    if (state != AppLifecycleState.resumed && opened != null) {
      setState(() => checking = true);
    }
    if (state == AppLifecycleState.resumed) {
      next = null;
      unawaited(sync());
    }
  }

  Future<void> sync() async {
    unawaited(receiveStock());
    if (!ready || reading) return;
    reading = true;
    final revision = IdentityRepository.sessionRevision.value;
    final cycle = lifecycleRevision;
    bool current() =>
        ready &&
        cycle == lifecycleRevision &&
        revision == IdentityRepository.sessionRevision.value;
    try {
      final kind = await channel.invokeMethod<String>('take');
      if (!current()) return;
      final tap = kind == 'days' || kind == 'today';
      if (!tap && next?.isAfter(DateTime.now()) == true) return;
      next = DateTime.now().add(const Duration(seconds: 30));
      if (await channel.invokeMethod<bool>('active') != true) {
        if (current()) gate.clear();
        return;
      }
      if (!current()) return;
      final repo = ref.read(identityProvider);
      final owner = await repo.diaryOwner();
      if (!current()) return;
      if (owner == null) {
        gate.clear();
        return;
      }
      Future<bool> verify() async =>
          current() && await repo.diaryOwner() == owner && current();
      Future<Map<String, int>> read() async {
        final archive = await checkArchive(repo, owner);
        if (!await verify()) throw StateError('会话变化');
        final board = await repo.authenticated((a, t) => a.todoBoard(t));
        final rows = await todoRows(owner);
        final dates = await specialDays(owner);
        if (!await verify()) throw StateError('会话变化');
        final confirmed = await repo.authenticated(
          (a, t) => a.personalArchive(t),
        );
        if (confirmed.owner != owner ||
            confirmed.ended.any(
              (e) => !archive.ended.any((old) => old.relation == e.relation),
            ) ||
            !await verify()) {
          throw StateError('会话变化');
        }
        final endedNow = confirmed.ended.map((e) => e.relation).toSet();
        final sharedNow = board.items.map((e) => e.todo).toSet();
        if (endedNow.difference(ended).isNotEmpty ||
            shared.difference(sharedNow).isNotEmpty) {
          closeSummary();
        }
        ended = endedNow;
        shared = sharedNow;
        final now = DateTime.now();
        final today = DateTime.utc(now.year, now.month, now.day);
        final remaining =
            dates
                .map(
                  (d) => nextAnniversary(d.date, now).difference(today).inDays,
                )
                .toList()
              ..sort();
        final ids = {
          for (final item in rows)
            if (item.state == null &&
                item.mine == 0 &&
                item.peer == 0 &&
                DateUtils.isSameDay(taskDay(item, now), now))
              item.id,
          for (final item in board.items)
            if (item.accepted &&
                item.senderMs == 0 &&
                item.recipientMs == 0 &&
                (item.dueMs == 0 ||
                    DateUtils.isSameDay(
                      DateTime.fromMillisecondsSinceEpoch(item.dueMs),
                      now,
                    )))
              item.todo,
        };
        return widgetSummary(now, ids.length, remaining.firstOrNull);
      }

      final ok = await gate.refresh(() async {
        try {
          return await read();
        } on ApiFailure catch (failure) {
          if (failure.code == 'network') throw const WidgetOffline();
          rethrow;
        }
      }, current);
      final nav = widget.navigator?.currentState;
      if (!ok || !tap || !current() || nav == null) return;
      closeSummary();
      final route = MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(kind == 'days' ? '纪念日' : '今日待办')),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: kind == 'days'
                  ? Anniversaries(repo: repo, owner: owner, verify: verify)
                  : Todos(repo: repo, owner: owner, verify: verify),
            ),
          ),
        ),
      );
      opened = route;
      unawaited(
        nav.push(route).whenComplete(() {
          if (opened == route) opened = null;
        }),
      );
    } catch (_) {
      if (current()) {
        gate.clear();
        next = DateTime.now().add(const Duration(seconds: 30));
      }
    } finally {
      reading = false;
    }
  }

  @override
  void dispose() {
    poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(changed);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(changed);
    poll = Timer.periodic(const Duration(seconds: 2), (_) => sync());
    ref.read(_updatesProvider).start(() => mounted && widget.unlocked());
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      ExcludeFocus(
        excluding: checking,
        child: Offstage(offstage: checking, child: widget.child),
      ),
      if (checking)
        const ColoredBox(
          color: Color(0xFFF9F8F0),
          child: Center(child: CircularProgressIndicator()),
        ),
    ],
  );
}

class _ForegroundUpdates with WidgetsBindingObserver {
  _ForegroundUpdates(this.repo);
  final IdentityRepository repo;
  _DiaryState? attached;
  bool Function() unlocked = () => false;
  bool tried = false, hasWork = false;
  Future<void> wake() async {
    if (!unlocked()) return;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(attached?.refreshArchive());
    }
    if (!tried && scope == null) {
      tried = true;
      try {
        await restore();
      } catch (_) {
        tried = false;
      }
    } else {
      await tick();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => lifecycle(state);
  Timer? timer;
  int epoch = 0;
  bool running = false, runAfterManual = false;
  LifeScope? scope;
  String? approval;
  String message = '', last = '';
  Set<int> samples = {};
  String key(String owner) =>
      '${IdentityRepository.sessionKey}.foreground.$owner';
  String? permit(String family) => scope?.family == family ? approval : null;
  void start(bool Function() check) {
    unlocked = check;
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(invalidate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(wake());
    });
    timer = Timer.periodic(const Duration(seconds: 5), (_) => wake());
  }

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(invalidate);
    timer?.cancel();
    epoch++;
  }

  void invalidate() {
    epoch++;
    tried = true;
    scope = null;
    approval = null;
    hasWork = false;
    samples = {};
    last = message = '';
    runAfterManual = false;
  }

  void lifecycle(AppLifecycleState state) {
    epoch++;
    if (state == AppLifecycleState.resumed) {
      unawaited(attached?.refreshArchive());
      unawaited(tick());
    } else {
      attached?.closeArchive();
    }
  }

  void refresh() {
    if (attached?.active == true) attached!.redrawUpdates();
  }

  Future<void> restore() async {
    final generation = epoch;
    final id = await repo.diaryOwner();
    if (id == null) return;
    if (generation != epoch || scope != null) return;
    final raw = await vault.read(key: key(id));
    if (generation != epoch || raw == null) return;
    final data = jsonDecode(raw);
    final saved = LifeScope.fromJson(data['scope']);
    if (saved.account != id) return;
    scope = saved;
    approval = data['approval'] as String;
    hasWork = true;
    last = data['last'];
    samples = Set<int>.from(data['samples']);
    refresh();
    unawaited(tick());
  }

  Future<void> save() => vault.write(
    key: key(scope!.account),
    value: jsonEncode({
      'scope': scope!.toJson(),
      'approval': approval,
      'last': last,
      'samples': samples.toList(),
    }),
  );
  Future<void> configure(_DiaryState page, {bool backup = false}) async {
    final id = page.owner!;
    final generation = ++epoch;
    bool valid() => page.active && generation == epoch && page.owner == id;
    try {
      if (approval != null && !backup) {
        invalidate();
        refresh();
        await vault.delete(key: key(id));
        return;
      }
      if (backup) {
        samples = samples.isEmpty ? {2, 3} : <int>{};
      } else {
        final board = await repo.authenticated((a, t) => a.lifeBoard(t));
        if (!valid()) return;
        final targets = board.scopes
            .where((s) => s.account == id && s.enabled)
            .toList();
        if (targets.isEmpty || !page.mounted) {
          message = '请先确认本机要接收的家庭分享';
          return;
        }
        final target = targets.length == 1
            ? targets.single
            : await showDialog<LifeScope>(
                context: page.context,
                builder: (c) => SimpleDialog(
                  title: const Text('自动更新哪一家的分享？'),
                  children: [
                    for (final t in targets)
                      SimpleDialogOption(
                        onPressed: () => Navigator.pop(c, t),
                        child: Text('${t.name} · ${t.family.substring(0, 8)}'),
                      ),
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消'),
                    ),
                  ],
                ),
              );
        if (target == null || !page.mounted || !valid()) return;
        if (await showDialog<bool>(
                  context: page.context,
                  builder: (c) => AlertDialog(
                    title: const Text('开启前台自动更新？'),
                    content: Text(
                      '${target.name} · ${target.family.substring(0, 8)}\n仅在应用前台重试此后逐条预览确认的文字。旧待核对项、私人内容和助手请求不发送。',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: const Text('确认开启'),
                      ),
                    ],
                  ),
                ) !=
                true ||
            !valid()) {
          return;
        }
        scope = target;
        approval = const Uuid().v4();
      }
      await save();
      if (valid()) {
        message = '';
        unawaited(tick());
      }
    } catch (_) {
      if (valid()) {
        invalidate();
        message = '设置未能确认，请联网核对本机授权和存储';
      } else if (page.active && approval == null) {
        message = '关闭未能保存，请重新核对';
      }
    } finally {
      refresh();
    }
  }

  List<Widget> controls(_DiaryState page) {
    final s = scope;
    final count =
        page.entries
            .where(
              (r) =>
                  r['textPending'] == true &&
                  (s == null || canShareIn(r, s.family)),
            )
            .length +
        samples.length;
    return [
      TextButton(
        onPressed: page.busy ? null : () => configure(page),
        child: Text(s == null ? '开启前台自动更新' : '关闭前台自动更新 · ${s.name}'),
      ),
      if (s != null) ...[
        Text('最近成功 · ${last.isEmpty ? "暂无" : last} · 未完成 $count'),
        TextButton(
          onPressed: page.busy ? null : () => configure(page, backup: true),
          child: Text(
            samples.isEmpty ? '允许续传模拟云备份 · 春游样例 2、3（共 1000 字节）' : '取消样例续传',
          ),
        ),
      ],
      if (message.isNotEmpty) Text(message),
    ];
  }

  Future<void> tick() async {
    final s = scope;
    final generation = epoch;
    bool valid() =>
        unlocked() &&
        generation == epoch &&
        attached?.busy != true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (s == null || running || !valid() || (!hasWork && samples.isEmpty)) {
      return;
    }
    running = true;

    final id = s.account;
    void guard() {
      if (!valid()) throw StateError('paused');
    }

    Future<void> success() async {
      guard();
      last = minuteLabel(DateTime.now());
      await save();
      guard();
    }

    try {
      if (await repo.diaryOwner() != id) return;
      final rows = await diaryRows(id, approval: approval);
      guard();
      if (samples.isEmpty &&
          !rows.any(
            (r) => r['textPending'] == true && r['approval'] == approval,
          )) {
        hasWork = false;
        return;
      }
      await repo.authenticated((api, t) async {
        guard();
        await api.verifyForeground(s, t);
        guard();
        message = '';
        for (final r in rows) {
          if (photoOnly(r) ||
              r['textPending'] != true ||
              r['approval'] != approval ||
              r['author'] != id ||
              r['trashedAt'] != null ||
              !canShareIn(r, s.family)) {
            continue;
          }
          if (r['draft'] != null) {
            message = '有冲突草稿，请手动核对';
            continue;
          }
          final people = {
            for (final p in r['recipients'] as List)
              Audience(p['family'], p['version'], p['id'], p['name']),
          };
          guard();
          final options = await recipients(api, t, id, s.family);
          guard();
          if (!allowed(people, options.keys.toSet(), s.family) ||
              people.any((p) => p.version != s.revision)) {
            throw StateError('接收人或权限已变化');
          }
          final check = LifeCheck(
            author: id,
            family: s.family,
            rosterVersion: s.revision,
            record: r['id'],
            shareGeneration: r['shareGeneration'] ?? 0,
            version: r['version'] ?? 0,
            readers: [for (final p in people) LifeReader(publicId: p.id)],
          );
          await api.checkLife(check, t);
          guard();
          await pendingLife(id, begin: check.record);
          final latest = (await diaryRows(
            id,
            recordId: check.record,
            approval: approval,
          )).singleWhere((x) => x['id'] == check.record);
          guard();
          if (jsonEncode(latest) != jsonEncode(r)) {
            throw StateError('记录已变化，请重新预览');
          }
          await api.foregroundText(
            ForegroundText(
              scope: s,
              text: LifeRequest.fromJson({
                ...check.toJson(),
                'content': sharedText(r),
              }),
            ),
            t,
          );
          guard();
          await markTextPending(id, r, false);
          guard();
          for (final item
              in (attached?.entries ?? <Map<String, dynamic>>[]).where(
                (x) =>
                    x['id'] == check.record &&
                    x['approval'] == approval &&
                    x['version'] == r['version'],
              )) {
            item.remove('textPending');
            item.remove('approval');
            item['textSharedVersion'] = r['version'] ?? 0;
          }
          attached?.syncStatus.remove(check.record);
          await success();
        }
        if (message.isEmpty) hasWork = false;
        if (samples.isEmpty) return;
        guard();
        var usage = await api.quotaUsage(t);
        for (final n in samples.toList()) {
          guard();
          if (usage.owner != id) throw StateError('账号已变化');
          final body = sampleText(id, n);
          if (!usage.files.any((f) => f.sample == n)) {
            usage = await api.foregroundSample(
              ForegroundSample(
                scope: s,
                upload: QuotaUpload(sample: n, content: body),
              ),
              t,
            );
            guard();
            if (!usage.accepted) throw StateError('模拟云空间已满');
          }
          final bytes = utf8.encode(body);
          if (usage.owner != id ||
              !usage.files.any(
                (f) =>
                    f.sample == n &&
                    f.checksum == sha256.convert(bytes).toString(),
              )) {
            throw StateError('备份摘要不符');
          }
          final copy = await api.exportSample(QuotaSample(sample: n), t);
          guard();
          if (copy.content != body) throw StateError('备份读回不符');
          samples.remove(n);
          await success();
          await vault.write(
            key: '${IdentityRepository.sessionKey}.backup-time-$id',
            value: last,
          );
        }
      });
    } catch (e) {
      if (valid()) {
        message = e is StateError
            ? e.message
            : e is ApiFailure &&
                  {
                    'scope_changed',
                    'sharing_stopped',
                    'trusted_device_required',
                    'file_id_conflict',
                  }.contains(e.code)
            ? '权限、删除状态或版本冲突，请手动核对'
            : '连接失败，前台自动重试';
      }
    } finally {
      running = false;
      if (valid()) refresh();
    }
  }
}
