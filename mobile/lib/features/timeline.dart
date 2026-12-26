import 'family_stories.dart';
import 'first_moments.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'anniversary.dart';
import 'archive_formats.dart';
import 'archive_marks.dart';
import 'clip_viewer.dart';
import 'diary.dart';
import 'diary_store.dart';
import 'identity/data/identity_repository.dart';
import 'moment.dart';
import 'moment_record.dart';
import 'offline_record.dart';
import 'media_review.dart';

part 'archive_browser.dart';
part 'archive_entry.dart';

class Moment {
  const Moment(
    this.person,
    this.label,
    this.day,
    this.kind,
    this.title, {
    this.tags = const {},
    this.clock,
    this.recordId,
    this.rights = '本人记录',
  });
  final String person, label, day, kind, title, rights;
  final String? clock, recordId;
  final Map<String, String> tags;
  String get category => switch (kind) {
    '重要事件' => '日程',
    '时光日记' => '日记',
    _ => kind,
  };
}

int compareMoments(Moment a, Moment b) {
  final date = b.day.compareTo(a.day);
  return date == 0 ? (b.clock ?? '').compareTo(a.clock ?? '') : date;
}

String _day(Object? raw) {
  final value = DateTime.tryParse('$raw'.split(' · ').first)?.toLocal();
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
    final stamp = row['starts'] ?? row['occurredAt'] ?? row['time'];
    final date = _day(stamp);
    final time = '$stamp'.contains(':')
        ? DateTime.tryParse('$stamp')?.toLocal()
        : null;
    final type = row['date'] == true || row['date'] == 1
        ? '约会'
        : row['video'] != null
        ? '视频'
        : row['photo'] != null
        ? '照片'
        : kind == '日程'
        ? '重要事件'
        : kind == '时光日记' && row['journalFamily'] != null
        ? '家庭回忆'
        : kind;
    final title = (row['title'] as String?)?.trim() ?? '';
    final body = (row['body'] as String?)?.trim().split('\n').first ?? '';
    final text = [
      if (kind == '健康') details(row),
      if (title.isNotEmpty) title else if (body.isNotEmpty) body,
    ].where((s) => s.isNotEmpty).join(' · ');
    yield Moment(
      key,
      subject,
      date,
      type,
      text.isEmpty ? type : text,
      recordId: row['id'],
      clock: time?.toString().substring(11, 16),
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
  String? status;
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
      status = null;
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
      var message = '';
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
          next.add(Moment('self', '自己', event.date, '纪念日', event.title));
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

  Future<Map<String, dynamic>?> _read(String id) async {
    final owner = widget.owner;
    if (!valid || await widget.repo.diaryOwner() != owner) return null;
    final marks = ArchiveMarks(owner);
    await marks.load();
    if (!valid || marks.contains(id)) return null;
    final rows = await diaryRows(owner, recordId: id);
    if (rows.isEmpty || await widget.repo.diaryOwner() != owner || !valid) {
      return null;
    }
    return rows.single;
  }

  @override
  Widget build(BuildContext context) {
    if (!valid || status == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('人生档案库')),
        body: Center(child: Text(loading ? '正在核对来源…' : '请重新进入档案库')),
      );
    }
    return ArchiveBrowser(
      items: items,
      status: status!,
      onRefresh: refresh,
      onRead: _read,
      onOpen: (tool) => open(switch (tool) {
        ArchiveTool.memories => const Diary(
          initialView: DiaryView.history,
          archive: true,
        ),
        ArchiveTool.anniversaries => const Diary(
          initialView: DiaryView.anniversaries,
        ),
        ArchiveTool.firsts => FirstMoments(widget.repo, widget.owner),
        ArchiveTool.stories => FamilyStories(widget.repo, widget.owner),
        ArchiveTool.export => ArchiveFormats(widget.owner, widget.repo),
        ArchiveTool.duplicates => MediaReview(widget.owner, widget.repo),
        ArchiveTool.large => MediaReview(
          widget.owner,
          widget.repo,
          archive: true,
        ),
        ArchiveTool.trash => const Diary(
          initialView: DiaryView.history,
          trash: true,
        ),
      }),
    );
  }
}
