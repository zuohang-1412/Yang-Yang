part of 'diary.dart';

final letterWrite = Provider<Future<void> Function(String, String)>(
  (_) =>
      (key, value) => vault.write(key: key, value: value),
);
final letterRepository = Provider<IdentityRepository?>(
  (_) => serverRecordsEnabled ? accountStorage : null,
);
final letterClock = Provider<DateTime Function()>((_) => DateTime.now);
String letterScope(String owner, String? family, String? member) =>
    'letters.${sha256.convert(utf8.encode(jsonEncode([owner, family, member])))}';
String letterDay(DateTime now) =>
    now.toLocal().toIso8601String().substring(0, 10);
bool futureDay(String day, DateTime now) {
  final d = DateTime.tryParse('${day}T00:00:00Z');
  return day.length == 10 &&
      d != null &&
      d.toIso8601String().substring(0, 10) == day &&
      day.compareTo(letterDay(now)) > 0;
}

String _letterState(String value) => switch (value) {
  'sealed' => '封存',
  'opened' => '已拆阅',
  'withdrawn' => '已撤回',
  _ => throw const FormatException(),
};

String _legacyLetterState(String value) => switch (value) {
  '封存' => 'sealed',
  '已拆阅' => 'opened',
  '已撤回' => 'withdrawn',
  _ => throw const FormatException(),
};

int _opensMs(String day) => DateTime.parse(day).millisecondsSinceEpoch;

Future<LetterList> _accountLetters(
  String owner,
  IdentityRepository storage,
) async {
  final scope = letterScope(owner, null, null);
  final imported = '$scope.account.v1';
  if (await vault.read(key: imported) != 'done') {
    final raw = await vault.read(key: scope);
    final legacy = (jsonDecode(raw ?? '[]') as List)
        .cast<Map<String, dynamic>>();
    for (var start = 0; start < legacy.length; start += 100) {
      final items = [
        for (final row in legacy.skip(start).take(100))
          LegacyLetter(
            letter: row['id'],
            day: row['day'],
            opensMs: _opensMs(row['day']),
            state: _legacyLetterState(row['state']),
            body: row['body'] ?? '',
          ),
      ];
      await storage.authenticatedOwner(
        owner,
        (api, token) =>
            api.importPrivateLetters(ImportLetters(items: items), token),
      );
    }
    await vault.write(key: imported, value: 'done');
  }
  return storage.authenticatedOwner(
    owner,
    (api, token) => api.privateLetters(token),
  );
}

Map<String, dynamic> _letterRow(LetterInfo row) => {
  'id': row.letter,
  'day': row.day,
  'opensMs': row.opensMs,
  'state': _letterState(row.state),
  'version': row.version,
};

bool _envelopeMatches(
  DateTime? day,
  String query,
  int number,
  DateTime date,
  String state,
) {
  if (day != null && !DateUtils.isSameDay(day, date)) return false;
  // Keep the same index in both views. Never read the letter body to filter.
  return '未来的信 第$number封 ${letterDay(date)} ${recordDateLabel(date)} $state'
      .contains(query);
}

Widget letterRow(
  int number,
  String status,
  DateTime date,
  VoidCallback? open, {
  Key? key,
}) => MomentRow(
  key: key,
  kind: MomentKind.letter,
  title: '第$number封 · $status',
  meta: '${date.month}月${date.day}日',
  shared: false,
  onTap: open,
);

class FutureLetters extends ConsumerStatefulWidget {
  const FutureLetters({
    required super.key,
    required this.owner,
    required this.current,
    this.expandedInitially = false,
    this.onDue,
    this.timeline,
    this.detailId,
  });
  final String? detailId;
  final String owner;
  final bool expandedInitially;
  final VoidCallback? onDue;
  final ({
    DateTime? day,
    String query,
    VoidCallback showAll,
    ValueChanged<DateTime> onScheduled,
  })?
  timeline;
  String get scope => letterScope(owner, null, null);
  final bool Function() current;
  @override
  ConsumerState<FutureLetters> createState() => _LettersState();
}

class _LettersState extends ConsumerState<FutureLetters>
    with WidgetsBindingObserver {
  late final storage = ref.read(letterRepository);
  final body = TextEditingController();
  DateTime? draftDay, newDay;
  bool picking = false;
  late final Timer timer;
  late final DateTime Function() now;
  List<Map<String, dynamic>> rows = [];
  late bool expanded = widget.expandedInitially, busy = false, ready = false;
  String message = '';
  String? reading, editing, confirm, openedBody, sealingId;
  bool get live => mounted && widget.current();
  bool get hasDraft =>
      body.text.isNotEmpty || draftDay != null || newDay != null;
  bool saving = false;
  bool due(Map<String, dynamic> row) {
    final opensMs = row['opensMs'];
    return row['state'] == '封存' &&
        (opensMs is int
            ? opensMs <= now().millisecondsSinceEpoch
            : (row['day'] as String).compareTo(letterDay(now())) <= 0);
  }

  @override
  void initState() {
    super.initState();
    now = ref.read(letterClock);
    WidgetsBinding.instance.addObserver(this);
    timer = Timer.periodic(const Duration(seconds: 15), (_) => refresh());
    run();
  }

  void refresh() {
    if (!live) return;
    if (storage != null &&
        !busy &&
        reading == null &&
        editing == null &&
        confirm == null &&
        body.text.isEmpty &&
        draftDay == null &&
        !picking) {
      unawaited(run(null, null, true));
    } else {
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      newDay = null;
      reading = confirm = editing = null;
      openedBody = null;
      expanded = false;
      epoch++;
      if (live) setState(() {});
    } else {
      refresh();
    }
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    body.dispose();
    super.dispose();
  }

  int epoch = 0;
  static Future<void>? tail;
  Future<void> run([
    String? action,
    Map<String, dynamic>? row,
    bool quiet = false,
  ]) async {
    if (!live || busy) return;
    setState(() {
      busy = true;
      saving = action != null;
      message = '';
      reading = openedBody = null;
    });
    final selected = editing == null ? draftDay : newDay;
    final date = selected == null ? '' : letterDay(selected);
    final target = editing;
    final ticket = epoch;
    final before = tail;
    final done = Completer<void>();
    tail = done.future;
    try {
      if (before != null) await before;
      if (!live || epoch != ticket) return;
      if (storage != null) {
        await runOnAccount(action, target, row, date, ticket);
        return;
      }
      final raw = await vault.read(key: widget.scope);
      if (!live) return;
      final next = (jsonDecode(raw ?? '[]') as List)
          .cast<Map<String, dynamic>>()
          .toList();
      if (action != null && epoch == ticket) {
        if (jsonEncode(next) != jsonEncode(rows)) {
          message = '信封已更新，请重新核对';
        } else {
          if (action == '封存' || action == '改期') {
            if (!futureDay(date, now())) {
              message = '请选择明天或以后的日期';
              return;
            }
            if (action == '封存') {
              if (body.text.trim().isEmpty) {
                message = '请先写信';
                return;
              }
              next.add({
                'id': const Uuid().v4(),
                'day': date,
                'body': body.text.trim(),
                'state': '封存',
              });
            } else {
              final index = next.indexWhere((e) => e['id'] == target);
              next[index] = {...next[index], 'day': date};
            }
          } else {
            final item = next.singleWhere((e) => e['id'] == row!['id']);
            if (action == '撤销') {
              item.remove('body');
              item['state'] = '已撤回';
            } else {
              if (!due(item) && item['state'] != '已拆阅') return;
              item['state'] = '已拆阅';
            }
          }
          await ref.read(letterWrite)(widget.scope, jsonEncode(next));
          letterChanges.value++;
          if (!live || epoch != ticket) return;
          if (action == '拆阅' && confirm == row!['id']) reading = confirm;
          if (action == '封存') {
            body.clear();
            draftDay = null;
          }
          newDay = null;
        }
        confirm = editing = null;
      }
      rows = next;
      ready = true;
    } catch (_) {
      if (live && ticket == epoch) {
        ready = false;
        if (storage != null) {
          // A retry must start from the current account version, never a
          // confirmation made against an older envelope.
          rows = [];
          resetEnvelope();
        }
        if (!quiet) message = '未能读取或保存信件，请检查连接后重试';
      }
    } finally {
      if (identical(tail, done.future)) tail = null;
      done.complete();
      if (live) {
        setState(() {
          busy = false;
          saving = false;
        });
      }
    }
  }

  Future<void> runOnAccount(
    String? action,
    String? target,
    Map<String, dynamic>? row,
    String date,
    int ticket,
  ) async {
    final owner = widget.owner;
    final storage = this.storage!;
    if (action == null) {
      final entries = await _accountLetters(owner, storage);
      if (!live || epoch != ticket) return;
      rows = entries.items.map(_letterRow).toList();
      ready = true;
      return;
    }
    if (epoch != ticket) return;
    final scheduling = action == '封存' || action == '改期';
    if (scheduling && !futureDay(date, now())) {
      message = '请选择明天或以后的日期';
      return;
    }
    final text = body.text.trim();
    if (action == '封存' && text.isEmpty) {
      message = '请先写信';
      return;
    }
    final change = switch (action) {
      '封存' => 'seal',
      '改期' => 'reschedule',
      '拆阅' => 'open',
      '撤销' => 'withdraw',
      _ => throw StateError('letter action'),
    };
    final edited = change == 'reschedule'
        ? rows.singleWhere((item) => item['id'] == target)
        : row;
    final id = change == 'seal'
        ? sealingId ??= const Uuid().v4()
        : edited!['id'] as String;
    final command = LetterCommand(
      action: change,
      letter: id,
      version: edited?['version'] as int? ?? 0,
      day: scheduling ? date : '',
      opensMs: scheduling ? _opensMs(date) : 0,
      body: change == 'seal' ? text : '',
    );
    final result = await storage.authenticatedOwner(
      owner,
      (api, token) => api.changePrivateLetter(command, token),
    );
    letterChanges.value++;
    if (!live || epoch != ticket) return;
    final fresh = _letterRow(result.item);
    final index = rows.indexWhere((item) => item['id'] == id);
    if (index < 0) {
      rows.add(fresh);
    } else {
      rows[index] = fresh;
    }
    if (change == 'open' && confirm == id) {
      reading = id;
      openedBody = result.body;
    }
    if (change == 'seal') {
      sealingId = null;
      body.clear();
      draftDay = null;
    }
    newDay = null;
    confirm = editing = null;
    ready = true;
    if (scheduling) widget.timeline?.onScheduled(DateTime.parse(date));
  }

  void resetEnvelope() {
    reading = openedBody = confirm = editing = null;
    newDay = null;
    message = '';
  }

  Future<void> pickDay([Map<String, dynamic>? row]) async {
    if (!live || busy || picking) return;
    FocusScope.of(context).unfocus();
    final ticket = epoch;
    final today = now().toLocal();
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    final old = row == null ? draftDay : newDay ?? DateTime.parse(row['day']);
    picking = true;
    try {
      final chosen = await pickRecordDate(
        context,
        old ?? tomorrow,
        firstDate: tomorrow,
        today: today,
        helpText: row == null ? '选择拆信日期' : '选择新的拆信日期',
      );
      if (!live || ticket != epoch || chosen == null) return;
      setState(() {
        resetEnvelope();
        if (row == null) {
          draftDay = chosen;
        } else {
          editing = row['id'];
          newDay = chosen;
        }
      });
    } finally {
      picking = false;
    }
  }

  Widget dateButton(DateTime? day, [Map<String, dynamic>? row]) => Surface(
    padding: 0,
    child: ListTile(
      key: Key(row == null ? 'letter-day' : 'letter-reschedule-day'),
      leading: const Icon(
        Icons.calendar_today_outlined,
        size: 21,
        color: Leaf.green,
      ),
      title: Text(day == null ? '选择拆信日期' : recordDateLabel(day)),
      subtitle: day == null
          ? const Text('从明天起，选一个想再读这封信的日子', style: Leaf.caption)
          : null,
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: busy ? null : () => pickDay(row),
    ),
  );

  Widget button(
    String label,
    VoidCallback action, {
    bool destructive = false,
  }) => TextButton(
    onPressed: busy ? null : action,
    style: destructive
        ? TextButton.styleFrom(foregroundColor: Leaf.clay)
        : null,
    child: Text(label),
  );

  Widget primary(
    String label,
    VoidCallback action, {
    bool destructive = false,
  }) => FilledButton(
    onPressed: busy ? null : action,
    style: destructive
        ? FilledButton.styleFrom(backgroundColor: Leaf.clay)
        : null,
    child: Text(label),
  );

  Widget envelope(Map<String, dynamic> row, int number) {
    final id = row['id'];
    final date = DateTime.parse(row['day']);
    final isDue = due(row);
    final sealed = row['state'] == '封存';
    final withdrawn = row['state'] == '已撤回';
    final status = isDue ? '已到期' : row['state'] as String;
    final icon = withdrawn
        ? Icons.undo_rounded
        : sealed && !isDue
        ? Icons.lock_outline_rounded
        : Icons.drafts_outlined;
    final label = '第$number封';
    final inTimeline = widget.timeline != null || widget.detailId != null;
    void confirmRead() => setState(() {
      resetEnvelope();
      confirm = id;
    });
    void confirmWithdrawal() => setState(() {
      resetEnvelope();
      confirm = 'cancel-$id';
    });
    final actions =
        inTimeline &&
            !withdrawn &&
            reading == null &&
            confirm == null &&
            editing == null
        ? Row(
            children: [
              if (isDue || !sealed)
                recordAction('拆阅', confirmRead, locked: busy),
              if (sealed) ...[
                recordAction('改期', () => pickDay(row), locked: busy),
                recordAction(
                  '撤销信件',
                  confirmWithdrawal,
                  locked: busy,
                  danger: true,
                ),
              ],
            ],
          )
        : null;
    final controls = <Widget>[
      if (reading == id) ...[
        if (!inTimeline) const Divider(),
        SelectableText(
          storage != null ? openedBody ?? '' : row['body'],
          style: const TextStyle(fontSize: 17, height: 1.7),
        ),
        button('收起信纸', () => setState(resetEnvelope)),
      ] else if (confirm == id) ...[
        const SizedBox(height: 14),
        primary('确认本人拆阅', () => run('拆阅', row)),
        button('取消', () => setState(resetEnvelope)),
      ] else if (confirm == 'cancel-$id') ...[
        if (!inTimeline) const Divider(),
        const Text('撤销后，信的正文将永久清除，无法恢复。'),
        const SizedBox(height: 12),
        primary('确认撤销$label并清除正文', () => run('撤销', row), destructive: true),
        button('取消', () => setState(resetEnvelope)),
      ] else if (editing == id) ...[
        if (!inTimeline) const Divider(),
        dateButton(newDay, row),
        const SizedBox(height: 12),
        primary('确认改期', () => run('改期')),
        button('取消改期', () => setState(resetEnvelope)),
      ] else if (!inTimeline && editing == null && !withdrawn) ...[
        const SizedBox(height: 8),
        if (isDue || !sealed) primary('拆阅', confirmRead),
        if (sealed)
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              button('改期', () => pickDay(row)),
              button('撤销信件', confirmWithdrawal, destructive: true),
            ],
          ),
      ],
    ];
    Widget detail() => RecordPage(
      kind: MomentKind.letter,
      title: '$label · $status',
      date: '拆信日期 · ${recordDateLabel(date)}',
      actions: actions,
      children: [
        if (message.isNotEmpty)
          Text(message, style: const TextStyle(color: Leaf.clay)),
        if (sealed && !isDue && editing == null && confirm == null)
          const Text('到期后可拆阅', style: Leaf.caption),
        ...controls,
      ],
    );
    if (widget.detailId != null) return detail();
    if (widget.timeline != null) {
      return RecordLink(
        key: ValueKey(id),
        row: (open) => letterRow(number, status, date, busy ? null : open),
        detail: (_) => detail(),
        onClosed: () => setState(resetEnvelope),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Surface(
        color: isDue ? Leaf.mint : Colors.white,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Mark(
                  icon,
                  tint: isDue ? Colors.white : Leaf.canvas,
                  tone: withdrawn ? Leaf.soft : Leaf.green,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        recordDateLabel(date),
                        style: Leaf.title.copyWith(
                          fontSize: 17,
                          color: withdrawn ? Leaf.soft : Leaf.ink,
                        ),
                      ),
                      Text('$label · $status', style: Leaf.caption),
                    ],
                  ),
                ),
              ],
            ),
            ...controls,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    if (widget.detailId case final id?) {
      final index = rows.indexWhere((row) => row['id'] == id);
      if (index < 0) {
        return RecordStatus(
          MomentKind.letter,
          message: message.isNotEmpty
              ? message
              : ready
              ? '信件已移除'
              : null,
        );
      }
      return envelope(rows[index], index + 1);
    }
    if (widget.onDue case final open?) {
      return rows.any(due)
          ? Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: open,
                icon: const Icon(Icons.mail_outline_rounded),
                label: const Text('有一封未来的信可以拆阅'),
              ),
            )
          : const SizedBox.shrink();
    }
    final timeline = widget.timeline;
    final composing = timeline == null ? expanded : widget.expandedInitially;
    final matching = rows.indexed
        .where((pair) {
          if (timeline == null) return true;
          final (index, row) = pair;
          return _envelopeMatches(
            timeline.day,
            timeline.query,
            index + 1,
            DateTime.parse(row['day']),
            due(row) ? '已到期' : row['state'],
          );
        })
        .toList()
        .reversed;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (timeline == null)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
            leading: Image.asset(
              'assets/letter.png',
              width: 46,
              excludeFromSemantics: true,
            ),
            title: const Text('留一封未来的信', style: Leaf.title),
            subtitle: const Text('仅自己可见 · 到期后可拆阅', style: Leaf.caption),
            trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
            onTap: busy
                ? null
                : () => setState(() {
                    expanded = !expanded;
                    resetEnvelope();
                  }),
          ),
        if (message.isNotEmpty)
          Text(message, style: const TextStyle(color: Leaf.clay)),
        if (!ready && !busy) button('重新核对信封', () => run()),
        if (timeline != null && busy && !ready) const LinearProgressIndicator(),
        if ((expanded || timeline != null) && ready) ...[
          if (composing && editing == null) ...[
            if (timeline == null) const SizedBox(height: 14),
            Text(
              storage == null
                  ? '仅保存在本机。到期只提醒你，每次拆阅都要确认。'
                  : '联网核对本人后查看。到期只提醒你，每次拆阅都要确认。',
            ),
            const Text('不会自动寄出，家人和监护人看不到信件。'),
            const SizedBox(height: 12),
            TextField(
              key: const Key('letter-body'),
              controller: body,
              enabled: !busy,
              maxLength: 1000,
              minLines: 4,
              maxLines: 8,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '写给未来的自己',
                hintText: '今天的你，想对那时的自己说些什么？',
                alignLabelWithHint: true,
              ),
            ),
            dateButton(draftDay),
            const SizedBox(height: 14),
            primary('封存信件', () => run('封存')),
          ],
          if (timeline == null || !composing) ...[
            if (matching.isNotEmpty) ...[
              SizedBox(height: timeline == null ? 24 : 12),
              Text(
                matching.any((p) => due(p.$2)) ? '有信到期，请本人确认拆阅' : '我的信件',
                style: Leaf.title,
              ),
              for (final readyToOpen in [true, false])
                for (final (index, row) in matching)
                  if (due(row) == readyToOpen) envelope(row, index + 1),
            ] else if (timeline != null) ...[
              const SizedBox(height: 32),
              const Icon(
                Icons.mail_outline_rounded,
                size: 36,
                color: Leaf.ochre,
              ),
              const SizedBox(height: 10),
              Text(
                timeline.query.isNotEmpty
                    ? '没有匹配的信件'
                    : rows.isEmpty
                    ? '还没有信件，点底部「＋」写一封吧'
                    : '这一天没有要拆的信',
                textAlign: TextAlign.center,
                style: Leaf.caption,
              ),
              if (rows.isNotEmpty && timeline.day != null)
                button('查看所有日期', timeline.showAll),
            ],
          ],
        ],
      ],
    );
  }
}

Future<void> migrateAccountLetters(String owner) async {
  if (serverRecordsEnabled) await _accountLetters(owner, accountStorage);
}

final letterChanges = ValueNotifier(0);
Future<bool> lettersDue(
  IdentityRepository? storage,
  String owner,
  DateTime now,
) async {
  if (storage != null) {
    try {
      final data = await _accountLetters(owner, storage);
      return data.items.any(
        (row) =>
            row.state == 'sealed' && row.opensMs <= now.millisecondsSinceEpoch,
      );
    } catch (_) {
      return false;
    }
  }
  final raw = await vault.read(key: letterScope(owner, null, null));
  return (jsonDecode(raw ?? '[]') as List).any(
    (e) =>
        e['state'] == '封存' &&
        (e['day'] as String).compareTo(letterDay(now)) <= 0,
  );
}
