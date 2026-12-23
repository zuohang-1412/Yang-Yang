import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'anniversary.dart';
import 'archive_marks.dart';
import 'archive_formats.dart';
import 'diary.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'offline_record.dart';
import 'media_review.dart';

class Moment {
  const Moment(
    this.person,
    this.label,
    this.day,
    this.kind,
    this.title, {
    this.tags = const {},
    this.rights = '本人记录',
  });
  final Map<String, String> tags;
  final String person, label, day, kind, title, rights;
}

int compareMoments(Moment a, Moment b) => b.day.compareTo(a.day);

String _day(Object? raw) {
  final value = DateTime.tryParse('$raw')?.toLocal();
  return value == null ? '' : calendarDay(value);
}

Iterable<Moment> localMoments(
  String owner,
  List<Map<String, dynamic>> rows,
  bool Function(String) archived,
) sync* {
  for (final row in rows) {
    if (row['author'] != owner ||
        row['trashedAt'] != null ||
        archived(row['id'])) {
      continue;
    }
    final kind = row['kind'] ?? '日记';
    if (!const ['日记', '时光日记', '健康', '日程', '影像'].contains(kind)) continue;
    final subject = row['subject'] ?? '自己';
    final key =
        row['memberKey'] ?? (subject == '自己' ? 'self' : 'note:${row['id']}');
    final date = _day(row['starts'] ?? row['occurredAt'] ?? row['time']);
    final type = row['video'] != null
        ? '视频'
        : row['photo'] != null
        ? '照片'
        : kind == '日程'
        ? '重要事件'
        : kind == '时光日记' && row['journalFamily'] != null
        ? '家庭回忆'
        : kind;
    final text = [
      if (kind == '健康') details(row),
      if ((row['body'] ?? '').isNotEmpty) row['body'],
    ].join(' · ');
    yield Moment(
      key,
      subject,
      date,
      type,
      text.isEmpty ? type : text,
      tags: journalPeople(row),
    );
  }
}

class LifeTimeline extends StatefulWidget {
  const LifeTimeline(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<LifeTimeline> createState() => _TimelineState();
}

class _TimelineState extends State<LifeTimeline> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  late final Timer timer;
  List<Moment> items = [];
  String? person, year;
  String status = '正在核对来源…';
  bool away = false, background = false, loading = false;
  int generation = 0;
  bool get valid =>
      mounted &&
      !away &&
      !background &&
      IdentityRepository.sessionRevision.value == revision;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    timer = Timer.periodic(const Duration(seconds: 10), (_) => refresh());
    refresh();
  }

  void clear() {
    generation++;
    loading = false;
    setState(() {
      items = [];
      status = '请重新进入档案库';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    background = state != AppLifecycleState.resumed;
    clear();
    if (valid) refresh();
  }

  @override
  void dispose() {
    timer.cancel();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> refresh() async {
    if (!valid || loading) return;
    loading = true;
    final visit = ++generation;
    bool current() => valid && visit == generation;
    final repo = widget.repo, owner = widget.owner;
    try {
      if (await repo.diaryOwner() != owner) throw StateError('owner');
      final marks = ArchiveMarks(owner);
      await marks.load();
      final next = <Moment>[];
      var message = '共享内容仅供查看。下载原件需回来源核验，导出和转交须分别授权。';
      try {
        await marks.sync(repo);
        if (!current()) return;
        final board = await repo.authenticated(
          (api, t) => api.timelineBoard(t),
        );
        if (board.owner != owner) throw StateError('owner');
        for (final e in board.items) {
          if (e.member.isEmpty && e.kind != '成长礼') continue;
          next.add(
            Moment(
              e.member.isEmpty ? 'self' : memberKey(e.family, e.member),
              e.label,
              _day(e.date),
              e.kind,
              e.title,
              rights: e.download ? '来源允许下载原件' : '仅查看',
            ),
          );
        }
        for (final event in await specialDays(owner)) {
          next.add(Moment('self', '自己', event.date, '重要事件', event.title));
        }
      } catch (_) {
        next.clear();
        message = '尚未联网核对，仅显示本机记录和已保存的归档设置';
      }
      if (!current()) return;
      next.addAll(
        localMoments(owner, await timelineRows(owner), marks.contains),
      );
      for (final v in (await memories(owner)).values) {
        if (v['hidden'] == false) {
          next.add(Moment('self', '自己', v['date'], '往事归档', v['kind']));
        }
      }
      if (await repo.diaryOwner() != owner) throw StateError('owner');
      if (current()) {
        setState(() {
          items = next..sort(compareMoments);
          status = message;
        });
      }
    } catch (_) {
      if (current()) clear();
    } finally {
      if (current()) loading = false;
    }
  }

  Future<void> open(Widget page) async {
    away = true;
    clear();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => page),
    );
    away = false;
    if (valid) await refresh();
  }

  @override
  Widget build(BuildContext context) {
    final labels = {
      for (final e in items) ...{e.person: e.label, ...e.tags},
    };
    final names = journalLabels(labels);
    final years = items
        .where((e) => e.day.length >= 4)
        .map((e) => e.day.substring(0, 4))
        .toSet();
    final filtered = items
        .where(
          (e) =>
              (person == null ||
                  person == e.person ||
                  e.tags.containsKey(person)) &&
              (year == null || e.day.startsWith(year!)),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('人生档案库'),
        actions: [
          TextButton(
            onPressed: valid
                ? () => open(ArchiveFormats(widget.owner, widget.repo))
                : null,
            child: const Text('导出预览'),
          ),
          IconButton(
            tooltip: '重新核对',
            onPressed: () => refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(status),
            if (valid) ...[
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => open(
                      const Diary(
                        initialView: DiaryView.history,
                        archive: true,
                      ),
                    ),
                    child: const Text('往事归档'),
                  ),
                  TextButton(
                    onPressed: () =>
                        open(const Diary(initialView: DiaryView.anniversaries)),
                    child: const Text('纪念日归档'),
                  ),
                  TextButton(
                    onPressed: () => open(
                      const Diary(initialView: DiaryView.history, trash: true),
                    ),
                    child: const Text('回收站'),
                  ),
                  TextButton(
                    onPressed: () =>
                        open(MediaReview(widget.owner, widget.repo)),
                    child: const Text('重复与相似影像'),
                  ),
                  TextButton(
                    onPressed: () => open(
                      MediaReview(widget.owner, widget.repo, archive: true),
                    ),
                    child: const Text('大文件与低频资料'),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('全部人物'),
                    selected: person == null,
                    onSelected: (_) => setState(() => person = null),
                  ),
                  for (final e in labels.entries)
                    ChoiceChip(
                      label: Text(e.key == 'self' ? e.value : names[e.key]!),
                      selected: person == e.key,
                      onSelected: (v) =>
                          setState(() => person = v ? e.key : null),
                    ),
                ],
              ),
              Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('全部年份'),
                    selected: year == null,
                    onSelected: (_) => setState(() => year = null),
                  ),
                  for (final y in years)
                    ChoiceChip(
                      label: Text(y),
                      selected: year == y,
                      onSelected: (v) => setState(() => year = v ? y : null),
                    ),
                ],
              ),
              if (filtered.isEmpty && !loading) const Text('当前范围没有可显示的记录'),
              for (final (i, e) in filtered.indexed) ...[
                if (i == 0 || filtered[i - 1].day != e.day)
                  Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Text(
                      e.day.isEmpty ? '日期待核对' : e.day,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.history),
                  title: Text(e.title),
                  subtitle: Text(
                    '${e.person == 'self' ? e.label : names[e.person]} · ${e.kind} · ${e.rights}',
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
