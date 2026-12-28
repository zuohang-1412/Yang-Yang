part of 'diary.dart';

// Check the written date before conversion: DateTime.tryParse normalizes
// impossible dates (notably February 29 in a non-leap year).
int? recallYear(String? stamp, DateTime today) {
  if (stamp == null || stamp.length < 10) return null;
  final date = stamp.substring(0, 10);
  final day = DateTime.tryParse(stamp)?.toLocal();
  if (day == null ||
      DateTime.tryParse(date)?.toIso8601String().split('T').first != date ||
      day.year >= today.year ||
      day.month != today.month ||
      day.day != today.day) {
    return null;
  }
  return day.year;
}

bool recallSource(Map<String, dynamic> row, String owner, String? family) =>
    row['author'] == owner &&
    row['kind'] == '时光日记' &&
    row['id'] is String &&
    row['photo'] is String &&
    row['trashedAt'] == null &&
    row['viewOnly'] != true &&
    row['draft'] == null &&
    row['journalFamily'] == family &&
    (family == null
        ? row['memberKey'] == null &&
              (row['recipients'] as List?)?.isNotEmpty != true
        : inFamily(row, family));

typedef _Slide = ({int year, String id, String? photo, _FamilyMedia? shared});

class _Recall extends StatefulWidget {
  const _Recall(this.owner, this.repo);
  final String owner;
  final IdentityRepository repo;
  @override
  State<_Recall> createState() => _RecallState();
}

class _RecallState extends State<_Recall> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  int generation = 0;
  bool foreground = true, busy = true, failed = false;
  List<LocalFamily> homes = [];
  String? family;
  List<_Slide> slides = [];
  Set<String> hidden = {};
  int index = 0;
  ui.Image? image;
  Timer? timer;
  DateTime today = DateTime.now();
  String get slot => 'recall.${archiveKey(widget.owner, Transport.origin)}';
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    reload();
  }

  void clear() {
    timer?.cancel();
    generation++;
    image?.dispose();
    image = null;
    slides = [];
    index = 0;
  }

  void lock() {
    clear();
    homes = [];
    if (mounted) {
      setState(() {
        busy = false;
        failed = true;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (active) {
      reload();
    } else {
      lock();
    }
  }

  @override
  void dispose() {
    IdentityRepository.sessionRevision.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    clear();
    super.dispose();
  }

  Future<void> reload({
    String? select,
    int? year,
    Set<String>? save,
    bool polling = false,
  }) async {
    if (!active) return;
    final old = slides.elementAtOrNull(index)?.id;
    if (!polling) {
      clear();
      setState(() {
        busy = true;
        failed = false;
      });
    }
    final ticket = ++generation;
    bool valid() => active && generation == ticket;
    final owner = widget.owner, repo = widget.repo, scope = family;
    final now = DateTime.now();
    // A stalled permission check must also expire the displayed preview.
    timer?.cancel();
    timer = Timer(const Duration(seconds: 10), () {
      if (valid()) lock();
    });
    ui.Image? decoded;
    try {
      if (save != null) {
        await vault.write(key: slot, value: jsonEncode(save.toList()));
      }
      final skip = Set<String>.from(
        jsonDecode(await vault.read(key: slot) ?? '[]'),
      );
      if (!valid()) return;
      final available = await repo.authenticatedOwner(
        owner,
        (a, t) => a.localFamilies(t),
      );
      if (!valid()) return;
      final items = <_Slide>[];
      if (!skip.contains('off')) {
        final home = scope == null
            ? null
            : available.items.singleWhere((h) => h.familyId == scope);
        final archive = ArchiveMarks(owner);
        await archive.load();
        await archive.sync(repo);
        if (!valid()) return;
        final rows = await diaryRows(owner);
        if (!valid()) return;
        for (final row in rows) {
          if (!recallSource(row, owner, scope) || archive.contains(row['id'])) {
            continue;
          }
          if (row['photoHash'] != null &&
              sha256.convert(utf8.encode(row['photo'])).toString() !=
                  row['photoHash']) {
            continue;
          }
          final y = recallYear(row['occurredAt'] ?? row['time'], now);
          final id = archiveKey(owner, 'local.${row["id"]}');
          if (y != null && !skip.contains(id)) {
            items.add((
              year: y,
              id: id,
              photo: row['photo'] as String,
              shared: null,
            ));
          }
        }
        if (home != null) {
          final board = await _mediaForHome(
            repo,
            owner,
            home.familyId,
            home.member,
            home.name,
            recall: true,
          );
          if (!valid()) return;
          for (final m in board.items) {
            if (m.outgoing || m.video || m.time == null) continue;
            final y = recallYear(m.time!.toIso8601String(), now);
            final id = archiveKey(owner, '${m.family}.${m.kind}.${m.asset}');
            if (y != null && !skip.contains(id)) {
              items.add((year: y, id: id, photo: null, shared: m));
            }
          }
        }
      }
      items.sort(
        (a, b) =>
            a.year == b.year ? a.id.compareTo(b.id) : b.year.compareTo(a.year),
      );
      final position = items.indexWhere(
        (s) => year != null ? s.year == year : s.id == (select ?? old),
      );
      final next = position < 0 ? 0 : position;
      final slide = items.elementAtOrNull(next);

      if (slide != null) {
        final shared = slide.shared;
        final bytes = shared == null
            ? base64Decode(slide.photo!)
            : await repo.authenticatedOwner(
                owner,
                (a, t) => _readMedia(a, t, shared, valid),
              );
        if (!valid()) return;
        decoded = await decodePhoto(bytes, preview: true);
        // Recheck the entire index after the read, including off-screen slides.
        if (valid() && scope != null) {
          final home = available.items.singleWhere((h) => h.familyId == scope);
          final fresh = await _mediaForHome(
            repo,
            owner,
            scope,
            home.member,
            home.name,
            recall: true,
          );
          if (items.any(
            (s) => s.shared != null && !fresh.items.contains(s.shared),
          )) {
            throw const ApiFailure('unavailable');
          }
        }
      }
      if (!valid()) {
        decoded?.dispose();
        return;
      }
      if (!DateUtils.isSameDay(now, DateTime.now())) {
        decoded?.dispose();
        return await reload();
      }
      clear();
      setState(() {
        today = now;
        homes = available.items;
        hidden = skip;
        slides = items;
        index = next;
        image = decoded;
        busy = false;
        failed = false;
      });
      if (!skip.contains('off')) {
        final midnight = DateTime(
          now.year,
          now.month,
          now.day + 1,
        ).difference(DateTime.now());
        timer = midnight <= const Duration(seconds: 5)
            ? Timer(midnight, () => reload())
            : Timer(const Duration(seconds: 5), () => reload(polling: true));
      }
    } catch (_) {
      decoded?.dispose();
      if (valid()) lock();
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = slides.elementAtOrNull(index);
    final off = hidden.contains('off');
    return Scaffold(
      appBar: AppBar(title: const Text('回看往年今天')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!active)
              const Text('请返回相册重新核对身份')
            else if (busy)
              const Text('正在核对照片权限')
            else if (failed) ...[
              const Text('暂时无法核对照片权限，已隐藏回顾。'),
              TextButton(
                onPressed: () {
                  family = null;
                  reload();
                },
                child: const Text('重新核对'),
              ),
            ] else ...[
              SwitchListTile(
                title: const Text('在本机开启回顾'),
                value: !off,
                onChanged: (v) => reload(
                  save: v ? ({...hidden}..remove('off')) : {...hidden, 'off'},
                ),
              ),
              if (!off) ...[
                Text('${today.month} 月 ${today.day} 日 · 按本机时区的记录日期回看'),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('本人相册'),
                      selected: family == null,
                      onSelected: (_) {
                        family = null;
                        reload();
                      },
                    ),
                    for (final h in homes)
                      ChoiceChip(
                        label: Text(h.name),
                        selected: family == h.familyId,
                        onSelected: (_) {
                          family = h.familyId;
                          reload();
                        },
                      ),
                  ],
                ),
                if (current == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Text('往年今天没有可回看的照片'),
                  )
                else ...[
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final y in slides.map((s) => s.year).toSet())
                        ChoiceChip(
                          label: Text('$y 年'),
                          selected: current.year == y,
                          onSelected: (_) => reload(year: y),
                        ),
                    ],
                  ),
                  SizedBox(
                    height: 260,
                    child: RawImage(image: image, fit: BoxFit.contain),
                  ),
                  Center(
                    child: Text(
                      current.shared == null ? '本人照片 · 预览' : '分享照片 · 仅展示预览',
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: '上一张',
                        icon: const Icon(Icons.chevron_left),
                        onPressed: index == 0
                            ? null
                            : () => reload(select: slides[index - 1].id),
                      ),
                      Text('${index + 1} / ${slides.length}'),
                      IconButton(
                        tooltip: '下一张',
                        icon: const Icon(Icons.chevron_right),
                        onPressed: index + 1 == slides.length
                            ? null
                            : () => reload(select: slides[index + 1].id),
                      ),
                    ],
                  ),
                  TextButton(
                    onPressed: () => reload(save: {...hidden, current.id}),
                    child: const Text('不再回顾这张照片'),
                  ),
                ],
                if (hidden.isNotEmpty)
                  TextButton(
                    onPressed: () => reload(save: {}),
                    child: const Text('恢复本机屏蔽的回顾'),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
