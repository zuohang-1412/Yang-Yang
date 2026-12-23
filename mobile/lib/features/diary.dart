import 'package:sqlite3/sqlite3.dart' show SqliteException;
import 'package:video_player/video_player.dart';

import 'dart:ui' as ui;
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'reminders.dart' show vault, sampleText;

import 'package:file_selector/file_selector.dart';

import 'dart:convert';

import 'offline_record.dart';
import 'family_space.dart';
import '../api/client.g.dart';
import '../api/transport.dart';
import '../app/design.dart';
import 'todo.dart';
import 'anniversary.dart';
import 'archive_marks.dart';
import 'visibility.dart';
import 'delete_dialog.dart';
import 'diary_store.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

part 'foreground.dart';
part 'archive_view.dart';
part 'photo_sync.dart';
part 'couple.dart';
part 'future_letter.dart';

DateTime? recordDay(Map<String, dynamic> row) =>
    DateTime.tryParse((row['occurredAt'] ?? row['time']).toString())?.toLocal();

String minuteLabel(DateTime value) =>
    value.toIso8601String().substring(0, 16).replaceFirst('T', ' ');

DateTime? parseEvent(String input, DateTime now) {
  final value = DateTime.tryParse(input);
  if (value == null ||
      value.year < 1 ||
      minuteLabel(value) != input ||
      value.isAfter(now)) {
    return null;
  }
  return value;
}

String subjectKey(Map<String, dynamic> row) =>
    row['memberKey'] ?? 'text:${row["subject"]}';

String memberKey(String family, String member) => 'member:$family:$member';

String storyLabel(Map<String, dynamic> row) {
  final day = recordDay(row);
  final time = day == null ? '日期未知' : minuteLabel(day);
  final kind = row['video'] != null
      ? '时光视频'
      : row['photo'] == null
      ? '时光日记'
      : '时光照片';
  final number = (row['id'] as String).split('-').first;
  final text = (row['body'] as String).trim().characters;
  return [
    '$time · $kind #$number',
    if (text.isNotEmpty) "${text.take(48)}${text.length > 48 ? '…' : ''}",
  ].join('\n');
}

Map<String, String> journalLabels(Map<String, String> names) {
  String short(String key) {
    final ref = key.split(':').last;
    return ref.length <= 8 ? ref : ref.substring(0, 8);
  }

  final seen = <String>{}, conflicts = <String>{};
  for (final key in names.keys) {
    if (!seen.add(short(key))) conflicts.add(short(key));
  }
  return {
    for (final e in names.entries)
      e.key:
          '${e.value} · ${conflicts.contains(short(e.key)) ? e.key.split(':').last : short(e.key)}',
  };
}

Map<String, String> journalPeople(Map<String, dynamic> row) {
  final group = row['journalFamily'];
  final tags = row['journalPeople'];
  if (row['kind'] != '时光日记' || group is! String || tags is! Map) return {};
  return {
    for (final e in tags.entries)
      if (e.key is String &&
          e.key.toString().startsWith('member:$group:') &&
          e.value is String)
        e.key as String: e.value as String,
  };
}

List<Map<String, dynamic>> onDay(
  List<Map<String, dynamic>> rows,
  DateTime? day, [
  String? filter,
]) => rows
    .where(
      (row) =>
          row['trashedAt'] == null &&
          (filter == null ||
              subjectKey(row) == filter ||
              journalPeople(row).containsKey(filter)) &&
          (day == null || DateUtils.isSameDay(recordDay(row), day)),
    )
    .toList();

List<Map<String, dynamic>> inMonth(
  List<Map<String, dynamic>> rows,
  DateTime month,
) => rows.where((row) {
  final date = recordDay(row);
  return date?.year == month.year && date?.month == month.month;
}).toList();

enum DiaryView { write, history, todos, anniversaries }

bool Function() journalPhotoGuard(
  bool Function() here,
  (String?, String?) Function() context,
) {
  final initial = context();
  return () => here() && initial.$1 != null && context() == initial;
}

final diaryAppendProvider = Provider((ref) => diaryRows);

final photoPickerProvider = Provider<Future<XFile?> Function()>(
  (ref) =>
      () => openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '图片',
            extensions: ['png', 'jpg', 'jpeg'],
            uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
          ),
        ],
      ),
);

class Diary extends ConsumerStatefulWidget {
  const Diary({
    this.pickFamily = false,
    this.initialView = DiaryView.write,
    this.archive = false,
    this.trash = false,
    super.key,
  });
  final bool pickFamily;
  final DiaryView initialView;
  final bool archive, trash;
  @override
  ConsumerState<Diary> createState() => _DiaryState();
}

class _DiaryState extends ConsumerState<Diary> {
  late final updates = ref.read(_updatesProvider);
  void redrawUpdates() => setState(() {});
  final body = TextEditingController(), subject = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  late DiaryView view = widget.initialView;
  String? owner, selected;
  MapEntry<String, String>? selection;
  String? get filter => selection?.key;
  final members = <String, String>{};
  final chosen = <Audience>{};
  final audienceOptions = <Audience, String>{};
  void resetScope() {
    audienceOptions.clear();
    chosen.clear();
  }

  LocalFamily? home, verified;
  static final visits = FamilyVisits();
  late int visit = visits.ticket;
  Future<void> verifyHome() async {
    final stillHere = captureVisit();

    verified = null;
    final expected = home;
    if (expected == null) return;
    final result = await ref
        .read(identityProvider)
        .authenticated((a, t) => a.localFamilies(t));
    if (!stillHere()) throw StateError('expired');
    verified = result.items.singleWhere(
      (h) => h.familyId == expected.familyId && h.member == expected.member,
    );
  }

  static ({int revision, String owner, LocalFamily family})? current;

  String? get family => home?.familyId ?? selected?.split(':')[1];
  Future<Map<Audience, String>> loadScope() => ref
      .read(identityProvider)
      .authenticated((api, token) => recipients(api, token, owner!, family));
  Future<void> chooseScope() async {
    final stillHere = captureVisit();

    setState(() {
      busy = true;
      resetScope();
      status = '正在核对接收人…';
    });
    try {
      await verifyHome();
      if (!stillHere()) return;
      final result = await loadScope();
      if (!stillHere()) return;
      audienceOptions.addAll(result);
      status = result.isEmpty ? '暂无已确认的接收人' : '请选择同一小家内的接收人';
    } catch (_) {
      if (stillHere()) status = '无法核对接收人，仍可仅自己保存';
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  Future<void> chooseMembers() async {
    final stillHere = captureVisit();

    setState(() {
      busy = true;
      members.clear();
      resetScope();
      status = '正在读取家庭名单…';
    });
    try {
      final homes = await ref
          .read(identityProvider)
          .authenticated((api, token) => api.myRosters(token));
      if (!stillHere()) return;
      for (final home in homes.items) {
        if (this.home != null &&
            (this.home!.familyId != home.familyId ||
                !home.people.any((p) => p.ref == this.home!.member))) {
          continue;
        }
        for (final person in home.people) {
          members[memberKey(home.familyId, person.ref)] =
              '${person.name} · ${home.name} · ${person.ref.substring(0, 8)}';
        }
      }
      status = members.isEmpty ? '暂无可选成员' : '请选择记录对象';
    } catch (_) {
      if (stillHere()) status = '名单暂不可用，仍可手填对象或回看本机记录';
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  Map<String, dynamic>? editing;
  final scroll = ScrollController();
  void select(Map<String, dynamic>? row) {
    setState(() {
      event = null;
      resetScope();
      view = DiaryView.write;
      clearDetails();
      editing = row;
      selected = row?['memberKey'];
      body.text = row?['draft'] ?? row?['body'] ?? '';
      subject.text = row?['subject'] ?? '';
      date = row?['date'] ?? false;
      backup = row?['backup'] ?? false;
      status = row?['draft'] == null ? '' : '已恢复旧版草稿，请核对下方最新正文';
    });
    scroll.jumpTo(0);
  }

  String status = '正在打开…';
  final detail = TextEditingController();
  String videoStatus = '';
  String? photo;
  void clearDetails() {
    detail.clear();
    videoStatus = '';
    photo = null;
    kind = '日记';
  }

  String? expandedStory;
  Widget storyImage(Map<String, dynamic> row, bool Function() active) {
    final id = row['id'] as String;
    final expanded = expandedStory == id;
    return StoryPhoto(
      key: ValueKey((row, expanded)),
      photo: row['photo'],
      digest: row['photoHash'],
      active: active,
      original: expanded,
      toggle: () {
        if (active()) setState(() => expandedStory = expanded ? null : id);
      },
    );
  }

  Future<void> pickPhoto() async {
    final here = captureVisit();
    setState(() => busy = true);
    try {
      if (kind == '时光日记') {
        final account = owner;
        final sameVisit = journalPhotoGuard(here, () => (owner, family));
        bool current() => sameVisit() && kind == '时光日记' && editing == null;
        final bytes = await const MethodChannel('yangyang/reminders')
            .invokeMethod<Uint8List>('journalPhoto');
        if (!current() || bytes == null) return;
        final data = await readPhoto(XFile.fromData(bytes));
        if (current() &&
            await ref.read(identityProvider).diaryOwner() == account &&
            current()) {
          setState(() {
            photo = data;
            status = '保存后原图仅留在本机';
          });
        }
        return;
      }
      final file = await ref.read(photoPickerProvider)();
      if (file == null || !here()) return;
      final data = await readPhoto(file);
      if (here()) setState(() => photo = data);
    } on FormatException catch (error) {
      if (here()) setState(() => status = error.message);
    } on PlatformException catch (error) {
      if (here()) {
        setState(
          () => status = error.code == 'size'
              ? '照片超过 4 MB，请重新选择'
              : '未能读取照片，可以继续写字',
        );
      }
    } catch (_) {
      if (here()) setState(() => status = '请选择不超过 4 MB 的有效 PNG 或 JPEG 图片');
    } finally {
      if (here()) setState(() => busy = false);
    }
  }

  Future<void> purchase(Map<String, dynamic> row, String item) async {
    final here = captureVisit();
    final id = owner!;
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !here()) {
        return;
      }
      await togglePurchase(id, row, item, here);
      final next = await diaryRows(id, includeTrash: true);
      if (here()) {
        setState(() {
          entries = next;
          syncStatus.remove(row['id']);
        });
      }
    } catch (_) {
      if (here()) setState(() => status = '清单有变化，请重新打开核对');
    } finally {
      if (here()) setState(() => busy = false);
    }
  }

  String? tagging;
  final roster = <String, String>{};
  void closeTags() {
    tagging = null;
    roster.clear();
  }

  Future<Map<String, String>> tagRoster(Map<String, dynamic> row) async {
    final homes = await ref
        .read(identityProvider)
        .authenticated((a, t) => a.myRosters(t));
    return journalLabels({
      for (final h in homes.items)
        if ((home == null ||
                home!.familyId == h.familyId &&
                    h.people.any((p) => p.ref == home!.member)) &&
            canTagInFamily(row, h.familyId))
          for (final p in h.people)
            memberKey(h.familyId, p.ref): '${p.name} · ${h.name}',
    });
  }

  Future<void> tags(Map<String, dynamic> row, [String? key]) async {
    final here = captureVisit();
    final id = owner!;
    bool active() => here() && owner == id;
    final people = journalPeople(row);
    final removing = key != null && people.remove(key) != null;
    setState(() {
      busy = true;
      closeTags();
    });
    try {
      final names = removing ? <String, String>{} : await tagRoster(row);
      if (!active()) return;
      if (key != null) {
        if (!removing) {
          if (!names.containsKey(key)) throw StateError('membership');
          people[key] = names[key]!;
        }
        final group = key.split(':')[1];
        await setJournalPeople(id, row, group, people, active);
        final next = await diaryRows(id, includeTrash: true);
        if (!active()) return;
        entries = next;
        if (filter == key) selection = null;
        names.removeWhere((k, _) => !k.startsWith('member:$group:'));
      }
      if (!removing) {
        tagging = row['id'];
        roster.addAll(names);
      }
      status = '';
    } catch (_) {
      if (active()) status = '无法核对标记，请重新打开日记后再试';
    } finally {
      if (active()) setState(() => busy = false);
    }
  }

  ArchiveMarks? marks;
  void archiveRedraw(VoidCallback update) => setState(update);
  late bool showArchive = widget.archive;
  bool refreshingArchive = false;
  void closeArchive() {
    if (!active || !showArchive) return;
    setState(() {
      showArchive = false;
      selection = null;
      day = null;
      expandedStory = null;
      clearExport();
      closeTags();
    });
  }

  Future<void> refreshArchive() async {
    final data = marks;
    if (!active || busy || refreshingArchive || data == null) return;
    final here = captureVisit();
    refreshingArchive = true;
    try {
      final before = data.remote;
      await data.sync(ref.read(identityProvider));
      if (here() &&
          data == marks &&
          (before.length != data.remote.length ||
              !before.containsAll(data.remote))) {
        setState(() {
          clearExport();
          selection = null;
          day = null;
          expandedStory = null;
          closeTags();
        });
        await refreshDerivatives(data.owner);
      }
    } catch (_) {
      // Explicit browsing keeps the local snapshot. No suggestions offline.
    } finally {
      refreshingArchive = false;
    }
  }

  bool journalOnly = false;
  String kind = '日记';
  bool date = false, backup = false, busy = false;
  List<Map<String, dynamic>> allEntries = [];
  List<Map<String, dynamic>> get entries =>
      allEntries.where((r) => inFamily(r, home?.familyId)).toList();
  set entries(List<Map<String, dynamic>> rows) => allEntries = rows;
  @override
  void initState() {
    super.initState();
    updates.attached = this;
    IdentityRepository.sessionRevision.addListener(lock);
    load();
  }

  DateTime? _day;
  DateTime? albumMonth;
  DateTime? get day => _day;
  set day(DateTime? value) {
    _day = value;
    albumMonth = null;
  }

  void chooseMonth(int year, int month) => setState(() {
    day = null;
    albumMonth = DateTime.utc(year, month);
    expandedStory = null;
    closeTags();
  });
  DateTime? event;
  ModalRoute<DateTime>? eventDialog;
  Future<void> pickEvent() async {
    final stillHere = captureVisit();

    var input = minuteLabel(event ?? DateTime.now());
    String? error;
    final result = await showDialog<DateTime>(
      context: context,
      builder: (c) {
        eventDialog = ModalRoute.of<DateTime>(c);
        return StatefulBuilder(
          builder: (c, refresh) => AlertDialog(
            title: const Text('补记发生时间'),
            scrollable: true,
            content: TextFormField(
              initialValue: input,
              autofocus: true,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: '本地时间（24 小时制）',
                helperText: '年-月-日 时:分',
                errorText: error,
              ),
              onChanged: (v) => input = v.trim(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  final value = parseEvent(input, DateTime.now());
                  if (value == null) {
                    refresh(() => error = '请填写有效时间，且不晚于现在');
                    return;
                  }
                  Navigator.pop(c, value);
                },
                child: const Text('确定'),
              ),
            ],
          ),
        );
      },
    );
    eventDialog = null;
    if (stillHere() && result != null) setState(() => event = result);
  }

  Future<void> pickDay() async {
    final stillHere = captureVisit();

    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: day ?? now,
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      confirmText: '确定',
      cancelText: '取消',
      helpText: '选择回看日期',
    );
    if (stillHere() && owner != null && picked != null) {
      setState(() => day = picked);
    }
  }

  Future<void> switchHome({bool personal = false}) async {
    if (!active || (busy && !readingBoard) || owner == null) return;
    if (editing != null ||
        detail.text.isNotEmpty ||
        photo != null ||
        body.text.isNotEmpty ||
        subject.text.isNotEmpty ||
        chosen.isNotEmpty ||
        event != null ||
        selected != null ||
        date ||
        backup) {
      setState(() => status = '请先保存或清空当前日记再切换家庭');
      return;
    }
    setState(() {
      busy = true;
      readingBoard = false;
      updates.epoch++;
      visit = visits.advance();
      showArchive = false;
      clearExport();
      expandedStory = null;
      closeTags();
      verified = null;
      members.clear();
      resetScope();
      selection = null;
      day = null;
      reception = '';
      syncStatus.clear();
      status = '正在核对家庭…';
    });

    final stillHere = captureVisit();
    final repo = ref.read(identityProvider);
    Future<List<LocalFamily>> fetch() => repo.authenticated(
      (api, t) async => (await api.localFamilies(t)).items,
    );
    try {
      if (personal) {
        await vault.delete(key: updates.key(owner!));
        if (!stillHere()) return;
        updates.invalidate();
        home = null;
        current = null;
        journalOnly = true;
        status = '';
        return;
      }
      final list = await fetch();
      if (!mounted || !stillHere()) return;
      final pick = await showDialog<LocalFamily>(
        context: context,
        builder: (c) {
          familyDialog = ModalRoute.of<LocalFamily>(c);
          return SimpleDialog(
            title: Text(list.isEmpty ? '暂无可切换家庭' : '切换家庭'),
            children: [
              for (final h in list)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(c, h),
                  child: Text('${h.name} · ${h.familyId.substring(0, 8)}'),
                ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
            ],
          );
        },
      );
      if (!stillHere()) return;
      final target = pick ?? home;
      if (target == null) {
        status = '';
        return;
      }
      final fresh = (await fetch()).singleWhere(
        (h) => h.familyId == target.familyId,
      );
      if (!stillHere()) return;

      if (fresh.member != target.member) {
        throw StateError('membership');
      }
      await openAttachments(owner!, fresh.familyId, fresh.member);
      if (!stillHere()) return;
      if (updates.scope != null &&
          (updates.scope!.family != fresh.familyId ||
              updates.scope!.member != fresh.member)) {
        await vault.delete(key: updates.key(owner!));
        if (!stillHere()) return;
        updates.invalidate();
      }
      home = verified = fresh;
      view = DiaryView.write;
      current = (revision: revision, owner: owner!, family: fresh);
      status = '';
    } catch (_) {
      if (stillHere()) {
        status = '无法核对家庭，请重试';
      }
    } finally {
      familyDialog = null;
      if (stillHere()) setState(() => busy = false);
    }
  }

  ModalRoute<LocalFamily>? familyDialog;
  void lock() {
    clearExport();
    closeTags();
    final picker = familyDialog;
    if (picker != null && picker.isActive) {
      picker.navigator?.removeRoute(picker);
    }
    updates.invalidate();
    home = verified = null;
    current = null;
    reception = '';
    final preview = syncDialog;
    if (preview != null && preview.isActive) {
      preview.navigator?.removeRoute(preview);
    }
    pendingStop = false;
    syncStatus.clear();
    final dialog = eventDialog;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
    day = null;
    selection = null;
    selected = null;
    members.clear();
    resetScope();
    clearDetails();
    body.clear();
    subject.clear();
    event = null;
    setState(() {
      owner = null;
      showArchive = false;
      marks = null;
      editing = null;
      entries = [];
      status = '账号已变化，请重新打开';
    });
  }

  @override
  void dispose() {
    if (updates.attached == this) updates.attached = null;
    IdentityRepository.sessionRevision.removeListener(lock);
    scroll.dispose();
    detail.dispose();
    body.dispose();
    subject.dispose();
    super.dispose();
  }

  final selectedPhotos = <String>{};
  List<Map<String, dynamic>> activePhotos() => onDay(entries, null)
      .where(
        (r) =>
            (marks?.contains(r['id']) ?? false) == showArchive &&
            selectedPhotos.contains(r['id']) &&
            eligiblePhoto(r, owner!, home!.familyId),
      )
      .toList();
  final exportIds = <String>{};
  StoryPlan? preview;
  int generation = 0;
  void clearExport() {
    generation++;
    selectedPhotos.clear();
    exportIds.clear();
    preview = null;
  }

  Future<void> prepareExport(StoryPlan? confirmed) async {
    final id = owner!;
    final here = captureVisit();
    final ticket = ++generation;
    final scope = home;
    bool valid() =>
        here() && owner == id && ticket == generation && home == scope;
    Future<bool> verify() async {
      if (!valid() ||
          await ref.read(identityProvider).diaryOwner() != id ||
          !valid()) {
        return false;
      }
      await verifyHome();
      return valid();
    }

    setState(() => busy = true);
    try {
      if (confirmed != null) {
        final picked = await clipChannel.invokeMethod<bool>('pickStories');
        if (picked != true) return;
        if (!valid()) {
          await clipChannel.invokeMethod('finishStories', false);
          return;
        }
      }
      final result = await exportStories(
        id,
        scope?.familyId,
        scope?.member,
        exportIds,
        verify,
        valid,
        confirm: confirmed,
      );
      if (!valid()) return;
      if (confirmed == null) {
        preview = result;
      } else {
        clearExport();
        status = '已导出到所选文件夹 · ${result.count} 篇';
      }
    } catch (_) {
      if (here() && owner == id && home == scope) {
        clearExport();
        status = '导出未完成，请检查所选文件夹有无残留，再核对权限和空间';
      }
    } finally {
      if (here()) setState(() => busy = false);
    }
  }

  void couple([Map<String, dynamic>? row]) {
    final here = captureVisit();
    final h = home!;
    final repo = ref.read(identityProvider);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _Couple(repo, h, row, () => here() && home == h),
      ),
    );
  }

  void photos([
    Map<String, dynamic>? row,
    bool video = false,
    bool history = false,
  ]) {
    final here = captureVisit();
    final h = home;
    final snapshot = history ? activePhotos() : null;
    final account = owner!;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _Photos(
          video,
          account,
          ref.read(identityProvider),
          h,
          row,
          () => here() && home == h,
          snapshot,
        ),
      ),
    );
  }

  bool Function() captureVisit() {
    final issued = visit;
    return () => active && issued == visit;
  }

  bool get active =>
      mounted &&
      visits.accepts(visit) &&
      revision == IdentityRepository.sessionRevision.value;
  Future<void> load({bool reloading = false}) async {
    final stillHere = captureVisit();

    try {
      final id = await ref.read(identityProvider).diaryOwner();
      if (id == null) {
        if (stillHere()) setState(() => status = '请先联网登录或进入账号核验身份');
        return;
      }
      final archive = ArchiveMarks(id);
      await archive.load();
      final rows = await diaryRows(id, includeTrash: true);
      await flushStops(id);
      if (stillHere()) {
        setState(() {
          owner = id;
          marks = archive;
          final last = current;
          if (last != null && last.revision == revision && last.owner == id) {
            home = last.family;
          }
          entries = rows;
          status = '';
        });
        unawaited(refreshArchive());
        if (!reloading && widget.pickFamily) await switchHome();
        if (active) await updates.restore();
      }
    } catch (_) {
      if (stillHere()) setState(() => status = '无法打开日记，请稍后重试');
    }
  }

  Widget? previewOf(Map<String, dynamic> row, bool Function() here) =>
      row['photo'] == null
      ? null
      : StoryPhoto(
          key: ValueKey((row['id'], row['version'])),
          photo: row['photo'],
          digest: row['photoHash'],
          active: here,
        );

  Future<void> recover(Map<String, dynamic> row, String? reason) async {
    final stillHere = captureVisit();

    final id = owner;
    if (id == null || busy || !stillHere()) return;
    setState(() => busy = true);
    try {
      if (reason != null) {
        await eraseTrash(
          id,
          row['id'],
          reason,
          () async =>
              await ref.read(identityProvider).diaryOwner() == id &&
              stillHere() &&
              owner == id,
          diaryVersion: row['version'],
        );
      } else {
        await restoreDiary(
          id,
          row,
          () async =>
              await ref.read(identityProvider).diaryOwner() == id &&
              stillHere() &&
              owner == id,
        );
      }
      if (stillHere()) await load(reloading: true);
      if (stillHere()) {
        setState(
          () => status = reason == null
              ? row['kind'] == '时光日记'
                    ? '已恢复时光日记，仅自己可见'
                    : '已恢复为私人日记'
              : '已永久清除',
        );
      }
    } catch (_) {
      if (stillHere()) setState(() => status = '已到期或权限变化，操作未完成');
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  Future<void> remove(Map<String, dynamic> row) async {
    final stillHere = captureVisit();

    final id = owner;
    if (id == null || busy || !stillHere()) return;
    final impact = [
      if (row['recipients'] != null)
        '已同步的文字将停止共享。离线时对方仍可能查看，联网后请打开同步核对。恢复不会重新分享。',
      if (row['video'] != null) '已发送的视频需在同步视频中单独撤回。',
      if (row['photo'] != null) '照片随故事保留，系统相册不变。已发送的照片需在同步照片中单独撤回。',
      row['kind'] == '时光日记' ? '这条时光日记将移入本机回收站。' : '这条私人日记将移入本机回收站。',
      '默认保留 30 天。关联草稿将清除，待备份将取消。',
    ].join();
    var days = 30;
    final ok = await confirmRemoval(
      context,
      impact,
      preview: row['kind'] == '时光日记'
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [Text(storyLabel(row)), ?previewOf(row, stillHere)],
            )
          : null,
      onDays: (v) => days = v,
    );
    if (ok != true || !stillHere() || busy) return;
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !stillHere()) {
        if (stillHere()) lock();
        return;
      }
      final next = await diaryRows(
        id,
        includeTrash: true,
        trash: true,
        trashDays: days,
        edit: (
          id: row['id'] as String,
          version: (row['version'] ?? 0) as int,
          text: '',
          active: () => stillHere() && owner == id,
        ),
      );
      if (stillHere()) {
        setState(() {
          if (expandedStory == row['id']) expandedStory = null;
          syncStatus.remove(row['id']);
          entries = next;
          status = '已移入本机回收站';
        });
        await flushStops(id);
      }
    } catch (_) {
      if (stillHere()) setState(() => status = '删除未完成，请重新打开核对');
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  bool pendingStop = false;
  Future<void> flushStops(String id) async {
    final stillHere = captureVisit();

    if (!stillHere()) return;
    final repo = ref.read(identityProvider);
    try {
      for (final key in await pendingLife(id)) {
        if (!stillHere()) return;
        await repo.authenticated((api, t) {
          if (!stillHere()) throw StateError('session');
          return api.stopLife(StopLife(author: id, record: key), t);
        });
        await pendingLife(id, complete: key);
      }
      if (stillHere()) setState(() => pendingStop = false);
    } catch (_) {
      if (stillHere()) setState(() => pendingStop = true);
    }
  }

  String syncFailure(Object error, String fallback) =>
      error is ApiFailure && error.code == 'trusted_device_required'
      ? '请先到「个人空间 → 我的设备」开通本机同步'
      : fallback;

  bool readingBoard = false;
  String reception = "";
  Future<void> showGrants() async {
    final stillHere = captureVisit();
    if (busy || owner == null || !stillHere()) return;
    setState(() {
      busy = true;
      reception = '';
    });
    try {
      await verifyHome();
      if (!stillHere()) return;
      final data = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.memberGrants(t));
      if (!mounted || !stillHere()) return;
      final rows = data.items
          .where((g) => home == null || g.family == home!.familyId)
          .toList();
      const roles = {'partner': '伴侣', 'parent': '家长', 'elder': '长辈'};
      await showDialog<bool>(
        context: context,
        builder: (c) {
          syncDialog = ModalRoute.of<bool>(c);
          return AlertDialog(
            title: const Text('成员与生活文字授权'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('本次联网核对结果。发送前会再次核对，接收范围由对方另行确认。'),
                  if (rows.isEmpty) const Text('暂无可核对的其他成员'),
                  for (final g in rows) ...[
                    const Divider(),
                    Text('${g.home}（${g.family.substring(0, 8)}）'),
                    Text(
                      '${roles[g.relation] ?? "成员"} · ${g.nickname}（${g.publicId}）',
                    ),
                    Text(g.canSend ? '本机可申请发送文字' : '本机不可发送文字'),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      );
      syncDialog = null;
    } catch (_) {
      if (stillHere()) setState(() => reception = '未能核对成员授权，请联网重试');
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  Future<void> showLife() async {
    final stillHere = captureVisit();

    final id = owner;
    if (id == null || busy || !stillHere()) return;
    setState(() {
      busy = true;
      reception = "";
    });
    try {
      await flushStops(id);
      if (!stillHere()) return;
      verified = null;
      await verifyHome();
      if (!stillHere()) return;
      setState(() => readingBoard = true);
      final board = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.lifeBoard(t));
      if (!mounted || !stillHere()) return;
      readingBoard = false;
      final scopes = board.scopes.where(
        (s) =>
            home == null ||
            (s.family == home!.familyId && s.member == home!.member),
      );
      final items = board.items.where(
        (i) => scopes.any((s) => s.enabled && s.family == i.family),
      );
      LifeScope? selected;
      // Keep an open view tied to a fresh online grant, including restored text.
      bool checking = false;
      final watch = items.isEmpty
          ? null
          : Timer.periodic(const Duration(seconds: 3), (timer) async {
              final route = syncDialog;
              if (checking ||
                  route == null ||
                  !route.isActive ||
                  !stillHere()) {
                return;
              }
              checking = true;
              try {
                final next = await ref
                    .read(identityProvider)
                    .authenticated((api, t) => api.lifeBoard(t))
                    .timeout(const Duration(seconds: 4));
                final activeScopes = next.scopes
                    .map((s) => jsonEncode(s.toJson()))
                    .toSet();
                final activeItems = next.items
                    .map((i) => jsonEncode(i.toJson()))
                    .toSet();
                if (scopes.every(
                      (s) => activeScopes.contains(jsonEncode(s.toJson())),
                    ) &&
                    items.every(
                      (i) => activeItems.contains(jsonEncode(i.toJson())),
                    )) {
                  return;
                }
              } catch (_) {
                // Failed checks close the view just like revoked access.
              } finally {
                checking = false;
              }
              if (timer.isActive &&
                  stillHere() &&
                  route.isActive &&
                  syncDialog == route) {
                route.navigator?.removeRoute(route);
                setState(() => reception = '同步内容或授权待核对，请联网重试');
              }
            });
      await showDialog<bool>(
        context: context,
        builder: (c) {
          syncDialog = ModalRoute.of<bool>(c);
          return AlertDialog(
            title: const Text('生活内容同步'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final scope in scopes) ...[
                    Text("接收版本 ${scope.generation}"),
                    Text('${scope.name}（${scope.family.substring(0, 8)}）'),
                    Text(
                      '本人 ${scope.account} · 本机 ${scope.device}（${scope.session.substring(0, 8)}）',
                    ),
                    const Text(
                      '仅接收确认后本家新共享给我或由我发出的生活文字。旧分享默认不带入，主动恢复家庭备份可找回仍获准的本人分享。私人日记和附件不带入。停止后本机不再显示本家同步文字。',
                    ),
                    TextButton(
                      onPressed: () {
                        selected = scope;
                        Navigator.pop(c, true);
                      },
                      child: Text(scope.enabled ? '停止本机接收' : '确认本机接收'),
                    ),
                    const Divider(),
                  ],
                  if (items.isEmpty) const Text('暂无可查看的同步文字'),
                  for (final item in items) ...[
                    Text('${item.incoming ? "来自" : "发给"} · ${item.peer}'),
                    Text(item.content),
                    const Divider(),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ).whenComplete(() => watch?.cancel());
      syncDialog = null;
      final scope = selected;
      if (!stillHere() || scope == null || scope.account != id) return;
      final request = LifeScope.fromJson({
        ...scope.toJson(),
        'enabled': !scope.enabled,
      });
      final result = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.changeLifeScope(request, t));
      if (stillHere()) {
        setState(
          () => reception = result.enabled ? '本机已开启接收，仅限之后的新分享' : '本机已停止接收',
        );
      }
    } catch (error) {
      if (stillHere()) {
        setState(() => reception = syncFailure(error, '无法在线核对，暂不展示同步文字'));
      }
    } finally {
      if (stillHere()) {
        setState(() {
          readingBoard = false;
          busy = false;
        });
      }
    }
  }

  ModalRoute<bool>? syncDialog;
  final syncStatus = <String, String>{};
  Future<void> syncEntry(Map<String, dynamic> row) async {
    final stillHere = captureVisit();

    final id = owner;
    if (!stillHere() || busy || id == null || row['author'] != id) return;
    if (photoOnly(row)) return;
    final key = row['id'] as String;
    final repo = ref.read(identityProvider);
    setState(() => busy = true);
    try {
      final people = {
        for (final p in row['recipients'] as List)
          Audience(p['family'], p['version'], p['id'], p['name']),
      };
      final target = people.first;
      if (this.home != null && target.family != this.home!.familyId) {
        throw StateError('family');
      }
      Future<void> check() async {
        final options = await repo.authenticated(
          (api, t) => recipients(api, t, id, target.family),
        );
        if (!stillHere() ||
            !allowed(
              people,
              options.keys.toSet(),
              row['memberKey']?.toString().split(':')[1],
            )) {
          throw StateError('scope');
        }
        final local = this.home;
        if (local != null &&
            options[target] !=
                '${local.name} · ${target.family.substring(0, 8)}') {
          throw StateError('changed');
        }
      }

      final permit = updates.permit(target.family);
      final home = this.home?.name ?? target.family;
      if (!mounted || !stillHere()) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) {
          syncDialog = ModalRoute.of<bool>(c);
          return AlertDialog(
            title: const Text('开启生活内容同步'),
            content: SingleChildScrollView(
              child: Text(
                '家庭 · $home\n接收人 · ${people.map((p) => "${p.name}（${p.id}）").join("、")}\n本次发送 1 条文字给 ${people.length} 人。附件 0 件。${permit == null ? '离线时留在本机，联网后需再次确认。' : '本次确认后允许前台自动重试此版本。'}接收人可查看。不自动发送其他记录或备份原件。账号、档案、关系和权限按授权独立同步。\n\n${sharedText(row)}',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('确认同步'),
              ),
            ],
          );
        },
      );
      syncDialog = null;
      if (!stillHere() || ok != true) return;
      if (permit != updates.permit(target.family)) return;
      await markTextPending(id, row, true, approval: permit);
      row['approval'] = permit;
      row['textPending'] = true;
      if (!stillHere()) return;
      if (permit != null) {
        updates.hasWork = true;
        updates.runAfterManual = true;
        return;
      }
      await verifyHome();
      if (!stillHere()) return;
      await check();
      if (!stillHere() || await repo.diaryOwner() != id || !stillHere()) {
        throw StateError('changed');
      }
      await pendingLife(id, begin: key);
      final latest = (await diaryRows(id)).singleWhere((r) => r['id'] == key);
      if (!stillHere() ||
          latest['trashedAt'] != null ||
          latest['version'] != row['version'] ||
          latest['body'] != row['body'] ||
          latest['recipients'].toString() != row['recipients'].toString()) {
        throw StateError('changed');
      }
      await repo.authenticated((api, t) async {
        if (!stillHere()) throw StateError('session');
        final check = LifeCheck(
          author: id,
          family: target.family,
          rosterVersion: target.version,
          record: key,
          version: row['version'] ?? 0,
          readers: [for (final p in people) LifeReader(publicId: p.id)],
        );
        return sendCheckedLife(api, t, check, sharedText(row), stillHere);
      });
      if (!stillHere()) return;
      await markTextPending(id, row, false);
      row.remove('textPending');
      if (stillHere()) syncStatus[key] = '已同步所选文字';
    } catch (error) {
      if (stillHere()) {
        syncStatus[key] = syncFailure(error, '未能确认同步结果，请联网重新核对范围');
      }
    } finally {
      if (stillHere()) {
        setState(() => busy = false);
        if (updates.runAfterManual) {
          updates.runAfterManual = false;
          unawaited(updates.tick());
        }
      }
    }
  }

  Future<void> clipAction([Map<String, dynamic>? row]) async {
    final account = owner;
    if (account == null || busy) return;
    final here = journalPhotoGuard(captureVisit(), () => (owner, family));
    AppLifecycleListener? importing;
    var interrupted = false;
    videoStatus = '';
    setState(() => busy = true);
    try {
      Future<void> view(Uri url) => _videoViewer(
        context,
        url,
        here,
        row == null,
        () async => await ref.read(identityProvider).diaryOwner() == account,
      );
      if (row == null) {
        final selected = await clipChannel.invokeMethod<bool>('journalVideo');
        if (selected != true && here()) {
          setState(() => videoStatus = '已取消选择视频');
        }
        if (selected != true ||
            !here() ||
            chosen.isNotEmpty ||
            (backup && family != null) ||
            editing != null ||
            kind != '时光日记') {
          return;
        }
        setState(() => busy = false);
        importing = AppLifecycleListener(
          onInactive: () {
            interrupted = true;
          },
        );
        await save(clip: view, clipActive: () => !interrupted && here());
      } else {
        await readClip(account, row['id'], here, view);
      }
    } catch (e) {
      if (here() && row != null && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法播放本机视频，请检查文件和设备支持的编码')));
      } else if (here()) {
        setState(
          () => videoStatus = e is PlatformException && e.code == 'size'
              ? '视频超过 50 MiB，请重新选择'
              : (e is SqliteException && e.resultCode == 13) ||
                    (e is PlatformException && e.code == 'space')
              ? '本机空间不足，请腾出空间后重试'
              : e is StateError && e.message == 'format'
              ? '视频格式不支持，请选择可播放的 MP4 或 MOV'
              : '视频损坏、无法读取或本机不支持此编码，请重新选择',
        );
      }
    } finally {
      importing?.dispose();
      if (row == null) await clipChannel.invokeMethod<void>('closeVideo');
      if (here()) setState(() => busy = false);
    }
  }

  Future<void> save({ClipViewer? clip, bool Function()? clipActive}) async {
    final stillHere = captureVisit();

    final id = owner;
    if (id == null || busy) return;
    if (body.text.trim().runes.length > 500) {
      setState(() => status = '正文最多 500 个字符');
      return;
    }
    if (body.text.trim().isEmpty &&
        !(editing == null &&
            kind == '时光日记' &&
            (photo != null || clip != null))) {
      setState(() => status = '写点内容再保存');
      return;
    }
    final now = DateTime.now();
    final journal = kind == '时光日记';
    final journalFamily =
        family ?? (chosen.isEmpty ? null : chosen.first.family);
    final entry = <String, dynamic>{
      'author': id,
      '_clip': ?clip,
      if (chosen.isNotEmpty) 'recipients': [for (final a in chosen) a.json],
      if (selected != null) 'memberKey': selected,
      'subject': subject.text.trim().isEmpty ? '自己' : subject.text.trim(),
      'date': date,
      'body': body.text.trim(),
      'backup': backup,
      if (journal && journalFamily != null) 'journalFamily': journalFamily,
      if (event != null || journal)
        'occurredAt': (event ?? now).toIso8601String(),
      'time': now.toIso8601String(),
    };
    setState(() => busy = true);
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !stillHere()) {
        if (stillHere()) lock();
        return;
      }
      if (chosen.isNotEmpty) {
        try {
          await verifyHome();
          if (!stillHere()) return;
          final current = await loadScope();
          if (!stillHere()) return;
          if (!allowed(chosen, current.keys.toSet(), family)) {
            setState(() {
              resetScope();
              status = '名单或授权有变化，尚未保存，请重新选择';
            });
            return;
          }
        } on ApiFailure catch (error) {
          if (error.code != 'network' || !stillHere()) rethrow;
          if (!allowed(chosen, audienceOptions.keys.toSet(), family)) rethrow;
        }
      }
      final old = editing;
      if (old == null) {
        entry.addAll(offlineFields(kind, detail.text, photo));
        if (!stillHere()) return;
      }
      final next = await ref.read(diaryAppendProvider)(
        id,
        includeTrash: true,
        append: old == null ? entry : null,
        appendActive: old == null
            ? () => stillHere() && owner == id && (clipActive?.call() ?? true)
            : null,
        edit: old == null
            ? null
            : (
                id: old['id'] as String,
                version: (old['version'] ?? 0) as int,
                text: entry['body'] as String,
                active: () => stillHere() && owner == id,
              ),
      );
      if (stillHere()) {
        setState(() {
          entries = next;
          if (old != null) syncStatus.remove(old['id']);
          if (event != null) day = DateUtils.dateOnly(event!);
          if (old == null) {
            journalOnly = journal;
            if (journal) {
              view = DiaryView.history;
              day = null;
              selection = null;
            }
          }
          editing = null;
          clearDetails();
          body.clear();
          subject.clear();
          selected = null;
          members.clear();
          resetScope();
          event = null;
          date = false;
          kind = '日记';
          backup = false;
          status =
              old != null &&
                  next.any((r) => r['id'] == old['id'] && r['draft'] != null)
              ? '记录已更新，改动另存为本机私密草稿'
              : '已加密保存在本机';
        });
      }
    } on FormatException catch (e) {
      if (stillHere()) setState(() => status = e.message);
    } catch (error) {
      if (clip != null) rethrow;
      if (stillHere()) {
        setState(
          () => status = journal && (photo != null || clip != null)
              ? '保存失败，请检查本机可用空间后重试'
              : '保存失败，请重试',
        );
      }
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stillHere = captureVisit();
    final locked = busy || editing != null;
    final history = entries
        .where(
          (r) =>
              (marks?.contains(r['id']) ?? false) == showArchive &&
              (!journalOnly || r['kind'] == '时光日记'),
        )
        .toList();
    final active = onDay(history, null);
    final month = albumMonth;
    final years = journalOnly
        ? active
              .map(recordDay)
              .whereType<DateTime>()
              .map((d) => d.year)
              .toSet()
              .toList()
        : <int>[];
    years.sort((a, b) => b.compareTo(a));
    final visible = onDay(
      month == null ? active : inMonth(active, month),
      day,
      filter,
    );
    final options = <String, String>{
      if (selection != null) selection!.key: selection!.value,
    };
    for (final row in active) {
      for (final tag in journalPeople(row).entries) {
        options.putIfAbsent(tag.key, () => '标记 · ${tag.value}');
      }
      options.putIfAbsent(
        subjectKey(row),
        () => row['memberKey'] == null
            ? '文字 · ${row["subject"]}'
            : row['subject'],
      );
    }
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (owner != null && view == DiaryView.history)
            IconButton(
              tooltip: '同步视频',
              onPressed: busy ? null : () => photos(null, true),
              icon: const Icon(Icons.video_library_outlined),
            ),
          if (owner != null && view == DiaryView.history)
            IconButton(
              tooltip: '同步照片',
              onPressed: busy ? null : () => photos(),
              icon: const Icon(Icons.photo_library_outlined),
            ),
          if (owner != null)
            TextButton(
              onPressed: busy && !readingBoard ? null : switchHome,
              child: Text(
                home == null
                    ? '切换家庭'
                    : '切换家庭 · ${home!.familyId.substring(0, 6)}',
              ),
            ),
        ],
        title: Text(switch (view) {
          DiaryView.write => '私人日记',
          DiaryView.history => '我的时光',
          DiaryView.todos => '待办清单',
          DiaryView.anniversaries => '纪念日历',
        }),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (verified != null && !busy)
              Text(
                '当前家庭 · ${verified!.name} · ${verified!.names}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            if (owner != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                child: Surface(
                  padding: 4,
                  child: Row(
                    children: [
                      for (final item in const [
                        (DiaryView.write, '写日记'),
                        (DiaryView.history, '时光'),
                        (DiaryView.todos, '待办'),
                        (DiaryView.anniversaries, '纪念日'),
                      ])
                        Expanded(
                          child: Semantics(
                            selected: view == item.$1,
                            child: TextButton(
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                  vertical: 8,
                                ),
                                foregroundColor: view == item.$1
                                    ? Colors.white
                                    : Leaf.soft,
                                backgroundColor: view == item.$1
                                    ? Leaf.green
                                    : null,
                              ),
                              onPressed: busy
                                  ? null
                                  : () {
                                      FocusScope.of(context).unfocus();
                                      scroll.jumpTo(0);
                                      closeArchive();
                                      setState(() => view = item.$1);
                                      unawaited(refreshArchive());
                                    },
                              child: Text(item.$2, textAlign: TextAlign.center),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                children: [
                  if (widget.trash &&
                      owner != null &&
                      !entries.any((r) => r['trashedAt'] != null))
                    const Text('本机回收站为空'),
                  if ((view == DiaryView.write || view == DiaryView.history) &&
                      entries.any((r) => r['trashedAt'] != null))
                    ExpansionTile(
                      initiallyExpanded: widget.trash,
                      title: const Text('本机回收站'),
                      children: [
                        for (final r in entries.where(
                          (r) => r['trashedAt'] != null,
                        ))
                          TrashTile(
                            key: ValueKey(r['id']),
                            end: DateTime.parse(r['expiresAt']),
                            title: r['kind'] == '时光日记'
                                ? storyLabel(r)
                                : r['body'],
                            preview: previewOf(r, stillHere),
                            subtitle: trashTiming(
                              r['trashedAt'],
                              r['expiresAt'],
                            ),
                            restore: '恢复',
                            expired: () => load(reloading: true),
                            onAction: busy
                                ? null
                                : (reason) => recover(r, reason),
                          ),
                      ],
                    ),
                  if (owner != null) ...[
                    if (view == DiaryView.write ||
                        view == DiaryView.history) ...[
                      if (reception.isNotEmpty)
                        Semantics(liveRegion: true, child: Text(reception)),
                      if (view == DiaryView.history && home != null)
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => couple(),
                          icon: const Icon(Icons.favorite_border),
                          label: const Text('两个人的合影'),
                        ),
                      ...updates.controls(this),
                      if (pendingStop)
                        const Text('停止共享待同步，对方可能仍可查看。联网后点下方按钮重试。'),
                      TextButton(
                        onPressed: busy ? null : showLife,
                        child: const Text('联网核对同步文字'),
                      ),
                      TextButton(
                        onPressed: busy ? null : showGrants,
                        child: const Text('联网核对成员授权'),
                      ),
                    ],
                    if (view == DiaryView.todos)
                      Todos(
                        repo: ref.read(identityProvider),
                        key: ValueKey('todo.$owner'),
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (stillHere() && id != owner) lock();
                          return stillHere() && id != null && id == owner;
                        },
                      ),
                    if (view == DiaryView.anniversaries)
                      Anniversaries(
                        family: home?.familyId,
                        repo: ref.read(identityProvider),
                        key: ValueKey((owner, visit)),
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (stillHere() && id != owner) lock();
                          return stillHere() && id != null && id == owner;
                        },
                      ),
                    if (view == DiaryView.write)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.lock_outline_rounded,
                                size: 17,
                                color: Leaf.green,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text('作者 · $owner', style: Leaf.caption),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          const Text(
                            '仅本人可见，本机加密保存。助手不会记住正文。',
                            style: Leaf.caption,
                          ),
                          const SizedBox(height: 18),
                          if (editing == null && !date) ...[
                            DropdownButton<String>(
                              value: kind,
                              items: [
                                for (final k in recordKinds)
                                  DropdownMenuItem(value: k, child: Text(k)),
                              ],
                              onChanged: busy
                                  ? null
                                  : (v) => setState(() {
                                      clearDetails();
                                      kind = v!;
                                    }),
                            ),
                            if (kind == '影像' || kind == '时光日记') ...[
                              TextButton(
                                onPressed: busy ? null : pickPhoto,
                                child: Text(
                                  kind == '影像' ? '选择本机图片' : '从相册加入一张照片',
                                ),
                              ),
                              if (kind == '时光日记' &&
                                  photo == null &&
                                  chosen.isEmpty &&
                                  (!backup || family == null))
                                TextButton(
                                  onPressed: locked ? null : () => clipAction(),
                                  child: const Text('选短视频并保存到本机'),
                                ),
                              if (kind == '时光日记' && videoStatus.isNotEmpty)
                                Semantics(
                                  liveRegion: true,
                                  child: Text(videoStatus),
                                ),
                              if (kind == '时光日记' && photo != null)
                                TextButton(
                                  onPressed: busy
                                      ? null
                                      : () => setState(() {
                                          photo = null;
                                          status = '';
                                        }),
                                  child: const Text('移除所选照片'),
                                ),
                              if (photo != null)
                                StoryPhoto(
                                  key: ObjectKey(photo),
                                  photo: photo,
                                  digest: null,
                                  active: stillHere,
                                ),
                              if (kind == '时光日记')
                                const Text(
                                  'PNG 或 JPEG，最多 4 MB。原图仅保存在本机。MP4 或 MOV 视频最多 50 MiB，选中即加密保存，仅自己可见。',
                                )
                              else
                                const Text('图片随记录加密保存，仅同步文字说明。'),
                            ],
                          ],
                          if (editing == null && prompts.containsKey(kind))
                            TextField(
                              key: const ValueKey('entryDetail'),
                              controller: detail,
                              enabled: !busy,
                              maxLines: kind == '购物清单' ? 4 : 1,
                              decoration: InputDecoration(
                                labelText: prompts[kind],
                              ),
                            ),
                          if (kind != '时光日记')
                            SegmentedButton<bool>(
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: false,
                                  icon: Icon(Icons.edit_note_rounded),
                                  label: Text('记事'),
                                ),
                                ButtonSegment(
                                  value: true,
                                  icon: Icon(Icons.favorite_border_rounded),
                                  label: Text('约会'),
                                ),
                              ],
                              selected: {date},
                              onSelectionChanged: editing != null || busy
                                  ? null
                                  : (s) => setState(() {
                                      date = s.single;
                                      clearDetails();
                                    }),
                            ),
                          TextButton(
                            onPressed: locked
                                ? null
                                : selected == null
                                ? chooseMembers
                                : () => setState(() {
                                    resetScope();
                                    selected = null;
                                    subject.clear();
                                  }),
                            child: Text(selected == null ? '选择家庭成员' : '取消成员选择'),
                          ),
                          if (!locked)
                            for (final item in members.entries)
                              ChoiceChip(
                                label: Text(item.value),
                                selected: selected == item.key,
                                onSelected: (yes) => setState(() {
                                  resetScope();
                                  selected = yes ? item.key : null;
                                  subject.text = yes ? item.value : '';
                                }),
                              ),
                          TextField(
                            controller: subject,
                            readOnly: selected != null,
                            enabled: !busy && editing == null,
                            enableSuggestions: false,
                            autocorrect: false,
                            maxLength: selected == null ? 40 : null,
                            decoration: const InputDecoration(
                              labelText: '记录对象（留空为自己）',
                            ),
                          ),
                          TextField(
                            key: const ValueKey('entryBody'),
                            controller: body,
                            enabled: !busy,
                            enableSuggestions: false,
                            autocorrect: false,
                            minLines: 4,
                            maxLines: 6,
                            maxLength: 500,
                            decoration: const InputDecoration(
                              labelText: '正文',
                              alignLabelWithHint: true,
                              hintText: '今天有哪些想留下的小事？',
                            ),
                          ),
                          if (editing == null) ...[
                            Text(
                              chosen.isEmpty
                                  ? '可见范围 · 仅自己'
                                  : '可见范围 · 已选 ${chosen.length} 人',
                            ),
                            const Text(
                              '同步未启用，仅在本机保存选择，不会发送。',
                              style: Leaf.caption,
                            ),
                            TextButton(
                              onPressed: busy ? null : chooseScope,
                              child: const Text('选择接收人'),
                            ),
                            if (audienceOptions.isNotEmpty)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => setState(resetScope),
                                child: const Text('仅自己'),
                              ),
                            for (final a in audienceOptions.keys)
                              CheckboxListTile(
                                title: Text('接收人 · ${a.name} · ${a.id}'),
                                subtitle: Text(audienceOptions[a]!),
                                value: chosen.contains(a),
                                onChanged:
                                    busy ||
                                        (chosen.isNotEmpty &&
                                            chosen.first.family != a.family)
                                    ? null
                                    : (v) => setState(() {
                                        if (v == true) {
                                          chosen.add(a);
                                        } else {
                                          chosen.remove(a);
                                        }
                                      }),
                              ),
                          ] else
                            Text(scopeLabel(editing!)),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('本篇加入个人备份'),
                            subtitle: const Text(
                              '个人内容需到免费额度页确认密钥并创建副本。家庭时光不随个人上传。',
                            ),
                            value: backup,
                            onChanged: editing != null || busy
                                ? null
                                : (v) => setState(() => backup = v!),
                          ),
                          if (editing == null)
                            Wrap(
                              children: [
                                TextButton(
                                  onPressed: busy ? null : pickEvent,
                                  child: Text(
                                    event == null
                                        ? '补记发生时间'
                                        : '发生于 ${minuteLabel(event!)}',
                                  ),
                                ),
                                if (event != null)
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => setState(() => event = null),
                                    child: const Text('取消补记'),
                                  ),
                              ],
                            ),
                          const SizedBox(height: 12),
                          if (editing == null)
                            const Text('原件仅存本机，手机丢失或卸载可能无法找回。'),
                          FilledButton(
                            onPressed: busy ? null : save,
                            child: Text(editing == null ? '保存到本机' : '保存修改'),
                          ),
                        ],
                      ),
                  ],
                  if (view == DiaryView.write && editing != null)
                    TextButton(
                      onPressed: busy ? null : () => select(null),
                      child: const Text('取消修改'),
                    ),
                  if (status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Semantics(liveRegion: true, child: Text(status)),
                    ),
                  if (owner != null &&
                      (view == DiaryView.write ||
                          view == DiaryView.history)) ...[
                    if (home != null && view == DiaryView.history)
                      TextButton(
                        onPressed: locked
                            ? null
                            : () => switchHome(personal: true),
                        child: const Text('回到个人时光（停止本机前台重试）'),
                      ),
                    if (owner != null && home == null && stillHere())
                      FutureLetters(
                        key: ValueKey((owner, visit)),
                        owner: owner!,
                        current: stillHere,
                      ),
                    if (marks != null)
                      Wrap(
                        children: [
                          FilterChip(
                            label: const Text('往事归档'),
                            selected: showArchive,
                            onSelected: locked
                                ? null
                                : (v) => setState(() {
                                    clearExport();
                                    selection = null;
                                    day = null;
                                    journalOnly = false;
                                    showArchive = v;
                                  }),
                          ),
                          if (showArchive)
                            TextButton(
                              onPressed: locked ? null : () => archiveAction(),
                              child: const Text('联网核对归档'),
                            ),
                        ],
                      ),
                    if (showArchive)
                      const Text(
                        '仅显示当前空间本人保留的记录。独立分享仍按原授权处理。纪念日请到「纪念日」查看个人回忆。',
                      ),
                    FilterChip(
                      label: const Text('只看时光日记'),
                      selected: journalOnly,
                      onSelected: locked
                          ? null
                          : (value) => setState(() {
                              clearExport();
                              journalOnly = value;
                              selection = null;
                              day = null;
                            }),
                    ),
                    if (journalOnly && exportIds.isNotEmpty) ...[
                      if (preview case final plan?) ...[
                        Text(plan.summary),
                        const Text('请选择本机文件夹。撤销分享无法收回已另存的副本。'),
                        FilledButton(
                          onPressed: locked || plan.count == 0
                              ? null
                              : () => prepareExport(plan),
                          child: const Text('确认导出'),
                        ),
                      ] else
                        TextButton(
                          onPressed: locked ? null : () => prepareExport(null),
                          child: Text('预览导出（${exportIds.length}）'),
                        ),
                      TextButton(
                        onPressed: () => setState(clearExport),
                        child: const Text('取消导出'),
                      ),
                    ],
                    if (years.isNotEmpty || month != null)
                      Wrap(
                        key: ValueKey((owner, visit)),
                        spacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          DropdownButton<int>(
                            hint: const Text('选择年份'),
                            value: years.contains(month?.year)
                                ? month?.year
                                : null,
                            items: [
                              for (final y in years)
                                DropdownMenuItem(value: y, child: Text('$y年')),
                            ],
                            onChanged: locked
                                ? null
                                : (y) => chooseMonth(
                                    y!,
                                    month?.month ??
                                        day?.month ??
                                        DateTime.now().month,
                                  ),
                          ),
                          DropdownButton<int>(
                            hint: const Text('选择月份'),
                            value: month?.month,
                            items: [
                              for (var m = 1; m <= 12; m++)
                                DropdownMenuItem(value: m, child: Text('$m月')),
                            ],
                            onChanged: locked
                                ? null
                                : (m) => chooseMonth(
                                    month?.year ?? years.first,
                                    m!,
                                  ),
                          ),
                          if (month != null)
                            TextButton(
                              onPressed: locked
                                  ? null
                                  : () => setState(() => day = null),
                              child: const Text('清除年月'),
                            ),
                        ],
                      ),
                    if (month != null)
                      Text(
                        '${month.year}年${month.month}月 · ${visible.length} 篇',
                      ),
                    if (month != null && visible.isEmpty && filter == null)
                      const Text('这个月还没有时光日记'),
                    if (journalOnly &&
                        month == null &&
                        visible.isEmpty &&
                        day == null &&
                        filter == null)
                      const Text('还没有时光日记。在「写日记」中选「时光日记」，写下文字即可。'),
                    if (!journalOnly &&
                        view == DiaryView.history &&
                        visible.isEmpty &&
                        filter == null &&
                        day == null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Image.asset(
                          'assets/meadow.png',
                          height: 146,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Center(child: Text('还没有日记', style: Leaf.title)),
                      TextButton(
                        onPressed: () => setState(() => view = DiaryView.write),
                        child: const Text('写下第一篇'),
                      ),
                    ],
                    const Section('回看日记'),

                    Wrap(
                      children: [
                        TextButton(
                          onPressed: locked
                              ? null
                              : () => setState(() => day = null),
                          child: const Text('全部'),
                        ),
                        TextButton(
                          onPressed: locked
                              ? null
                              : () {
                                  final now = DateTime.now();
                                  setState(
                                    () => day = DateTime(
                                      now.year,
                                      now.month,
                                      now.day - 1,
                                    ),
                                  );
                                },
                          child: const Text('昨天'),
                        ),
                        TextButton(
                          onPressed: locked
                              ? null
                              : () => setState(
                                  () =>
                                      day = DateUtils.dateOnly(DateTime.now()),
                                ),
                          child: const Text('今天'),
                        ),
                        TextButton(
                          onPressed: locked ? null : pickDay,
                          child: const Text('具体日期'),
                        ),
                      ],
                    ),
                    if (options.isNotEmpty || filter != null)
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('全部对象'),
                            selected: filter == null,
                            onSelected: locked
                                ? null
                                : (_) => setState(() => selection = null),
                          ),
                          for (final item in options.entries)
                            ChoiceChip(
                              label: Text(item.value),
                              selected: filter == item.key,
                              onSelected: locked
                                  ? null
                                  : (yes) => setState(() => selection = item),
                            ),
                        ],
                      ),
                    if (filter != null && visible.isEmpty)
                      const Text('该对象在当前范围内没有记录'),
                    if (day != null)
                      Text('回看 · ${day!.toIso8601String().substring(0, 10)}'),
                    if (filter == null && day != null && visible.isEmpty)
                      const Text('这一天还没有记录'),
                  ],
                  if (view == DiaryView.write || view == DiaryView.history)
                    for (final row in visible)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "${recordDay(row)?.toIso8601String().substring(0, 10) ?? '日期未知'} · ${row['date'] == true ? '约会' : row['kind'] ?? '记事'} · ${row['subject']}",
                                style: Leaf.caption.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: Leaf.green,
                                ),
                              ),
                              if (row['occurredAt'] != null &&
                                  recordDay(row) != null)
                                Text(
                                  "发生于 ${minuteLabel(recordDay(row)!)} · 创建于 ${row['time'].toString().replaceFirst('T', ' ').split('.').first}",
                                ),
                              const SizedBox(height: 12),
                              Text(
                                row['body'] as String,
                                style: const TextStyle(
                                  fontSize: 17,
                                  height: 1.7,
                                ),
                              ),
                              const SizedBox(height: 10),
                              if (marks != null &&
                                  row['author'] == owner &&
                                  [
                                    null,
                                    '日记',
                                    '时光日记',
                                    '影像',
                                  ].contains(row['kind']))
                                TextButton(
                                  onPressed: locked
                                      ? null
                                      : () => archiveAction(row),
                                  child: Text(
                                    showArchive ? '移出往事归档' : '收入往事归档',
                                  ),
                                ),
                              if (row['kind'] == '时光日记') ...[
                                if (journalOnly)
                                  CheckboxListTile(
                                    key: ValueKey('export-${row['id']}'),
                                    title: const Text('选入导出'),
                                    value: exportIds.contains(row['id']),
                                    onChanged: locked
                                        ? null
                                        : (value) => setState(() {
                                            preview = null;
                                            if (value == true) {
                                              exportIds.add(row['id']);
                                            } else {
                                              exportIds.remove(row['id']);
                                            }
                                          }),
                                  ),
                                Wrap(
                                  children: [
                                    for (final tag in journalPeople(
                                      row,
                                    ).entries)
                                      InputChip(
                                        label: Text('标记 · ${tag.value}'),
                                        deleteButtonTooltipMessage: '取消标记',
                                        onDeleted: locked
                                            ? null
                                            : () => tags(row, tag.key),
                                      ),
                                    TextButton(
                                      onPressed: locked
                                          ? null
                                          : () => tagging == row['id']
                                                ? setState(closeTags)
                                                : tags(row),
                                      child: Text(
                                        tagging == row['id'] ? '完成标记' : '标记人物',
                                      ),
                                    ),
                                  ],
                                ),
                                if (tagging == row['id']) ...[
                                  Text(
                                    roster.isEmpty ? '暂无可标记成员' : '点选即保存。首次标记会将故事归入该家庭，取消标记仍保留故事。不会授权或发送。',
                                  ),
                                  Wrap(
                                    children: [
                                      for (final e in roster.entries)
                                        FilterChip(
                                          label: Text(e.value),
                                          selected: journalPeople(row)
                                              .containsKey(e.key),
                                          onSelected: locked
                                              ? null
                                              : (_) => tags(row, e.key),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                              if (row['shopping'] case final Map items)
                                for (final item in items.keys)
                                  CheckboxListTile(
                                    title: Text(item),
                                    value: items[item],
                                    onChanged: locked
                                        ? null
                                        : (_) => purchase(row, item),
                                  )
                              else if (details(row).isNotEmpty)
                                Text(details(row)),
                              if (row.containsKey('photo') ||
                                  row.containsKey('photoHash'))
                                storyImage(row, stillHere),
                              if (row['video'] != null)
                                TextButton(
                                  onPressed: locked
                                      ? null
                                      : () => clipAction(row),
                                  child: const Text('播放本机视频'),
                                ),
                              Text(scopeLabel(row), style: Leaf.caption),
                              if (row['video'] != null &&
                                  home != null &&
                                  inFamily(row, home!.familyId))
                                TextButton(
                                  onPressed: locked
                                      ? null
                                      : () => photos(row, true),
                                  child: const Text('选择视频同步权限'),
                                ),
                              if (home != null &&
                                  eligiblePhoto(
                                    row,
                                    owner!,
                                    home!.familyId,
                                  )) ...[
                                CheckboxListTile(
                                  key: ValueKey('share-${row['id']}'),
                                  title: const Text('选入旧合影'),
                                  value: selectedPhotos.contains(row['id']),
                                  onChanged: locked
                                      ? null
                                      : (v) => setState(() {
                                          if (v == true) {
                                            selectedPhotos.add(row['id']);
                                          } else {
                                            selectedPhotos.remove(row['id']);
                                          }
                                        }),
                                ),
                                if (selectedPhotos.contains(row['id']))
                                  TextButton(
                                    onPressed:
                                        locked ||
                                            activePhotos().length !=
                                                selectedPhotos.length
                                        ? null
                                        : () => photos(row, false, true),
                                    child: Text(
                                      '主动分享旧记录（${selectedPhotos.length} 张）',
                                    ),
                                  ),
                              ],
                              if (row['photo'] is String &&
                                  home != null &&
                                  inFamily(row, home!.familyId))
                                TextButton(
                                  onPressed: busy ? null : () => photos(row),
                                  child: const Text('选择照片同步权限'),
                                ),
                              if (row['photo'] is String &&
                                  row['author'] == owner &&
                                  row['kind'] == '时光日记' &&
                                  row['trashedAt'] == null &&
                                  home != null &&
                                  inFamily(row, home!.familyId))
                                TextButton(
                                  onPressed: locked ? null : () => couple(row),
                                  child: const Text('分享为伴侣合影'),
                                ),
                              if (photoOnly(row))
                                Text(
                                  row['video'] != null
                                      ? '视频仅保存在本机'
                                      : '照片默认仅本机，添加正文后可单独发送文字',
                                )
                              else if ((row['recipients'] as List?)
                                          ?.isNotEmpty ==
                                      true &&
                                  editing == null) ...[
                                TextButton(
                                  onPressed: busy ? null : () => syncEntry(row),
                                  child: const Text('预览生活内容同步'),
                                ),
                                if (row['textPending'] == true)
                                  if (row['approval'] != null &&
                                      row['approval'] == updates.approval)
                                    const Text('已确认 · 等待前台核对')
                                  else
                                    const Text('待发送或核对结果 · 请联网重新预览并确认，不会自动发送'),
                                if (syncStatus.containsKey(row['id']))
                                  Text(syncStatus[row['id']]!),
                              ],
                              Text(
                                "作者 ${row['author']} · ${row['backup'] == true
                                    ? '个人备份待处理'
                                    : row['recipients'] == null
                                    ? '仅本机'
                                    : '原记录留在本机'}",
                                style: Leaf.caption,
                              ),
                              if (editing == null)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    TextButton(
                                      key: ValueKey('remove-${row['id']}'),
                                      style: TextButton.styleFrom(
                                        foregroundColor: Leaf.clay,
                                      ),
                                      onPressed: busy
                                          ? null
                                          : () => remove(row),
                                      child: const Text("删除记录"),
                                    ),
                                    TextButton(
                                      key: ValueKey(row['id']),
                                      onPressed: busy
                                          ? null
                                          : () async {
                                              if (detail.text.isNotEmpty ||
                                                  photo != null ||
                                                  body.text.isNotEmpty ||
                                                  event != null ||
                                                  subject.text.isNotEmpty ||
                                                  date ||
                                                  backup) {
                                                final ok = await showDialog<bool>(
                                                  context: context,
                                                  builder: (c) => AlertDialog(
                                                    title: const Text(
                                                      '放弃未保存的新记录？',
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              c,
                                                              false,
                                                            ),
                                                        child: const Text(
                                                          '继续填写',
                                                        ),
                                                      ),
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              c,
                                                              true,
                                                            ),
                                                        child: const Text('放弃'),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                if (ok != true ||
                                                    !stillHere() ||
                                                    busy) {
                                                  return;
                                                }
                                              }
                                              select(row);
                                            },
                                      child: Text(
                                        row['draft'] == null
                                            ? '修改记录'
                                            : '核对私密草稿',
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Keep the viewer inside its story so removing the row also removes the image.
class StoryPhoto extends StatefulWidget {
  const StoryPhoto({
    super.key,
    required this.photo,
    required this.digest,
    this.original = false,
    this.toggle,
    required this.active,
  });
  final Object? photo, digest;
  final bool original;
  final VoidCallback? toggle;
  final bool Function() active;
  @override
  State<StoryPhoto> createState() => _StoryPhotoState();
}

class _StoryPhotoState extends State<StoryPhoto> {
  ui.Image? image;
  bool failed = false, loading = true;
  bool get original => widget.original;
  final viewerKey = GlobalKey();
  final transform = TransformationController();
  @override
  void initState() {
    super.initState();
    load(original);
  }

  @override
  void dispose() {
    image?.dispose();
    transform.dispose();
    super.dispose();
  }

  Future<void> load(bool full) async {
    ui.Image? next;
    try {
      final data = widget.photo as String;
      if (data.length > 5592408 ||
          widget.digest != null &&
              sha256.convert(utf8.encode(data)).toString() != widget.digest) {
        throw const FormatException();
      }
      next = await decodePhoto(
        base64Decode(data),
        preview: !full,
        legacy: widget.digest == null,
      );
    } catch (_) {
      next = null;
    }
    if (!mounted || !widget.active()) {
      next?.dispose();
      return;
    }
    setState(() {
      image?.dispose();
      image = next;
      failed = image == null;

      loading = false;
      transform.value = Matrix4.identity();
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, _, child) {
      if (!widget.active()) return const SizedBox.shrink();
      if (failed) {
        return Column(
          children: [
            const Text('原图缺失、损坏或尺寸过大，故事仍保留'),
            if (original)
              TextButton(onPressed: widget.toggle, child: const Text('收起原图')),
          ],
        );
      }
      if (loading) return const Text('正在读取照片…');
      return Column(
        children: [
          if (original)
            SizedBox(
              height: 320,
              width: double.infinity,
              child: InteractiveViewer(
                key: viewerKey,
                transformationController: transform,
                maxScale: 32,
                child: RawImage(
                  image: image,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.none,
                ),
              ),
            )
          else
            RawImage(image: image, height: 100, fit: BoxFit.contain),
          Wrap(
            children: [
              if (widget.toggle != null)
                TextButton(
                  onPressed: widget.toggle,
                  child: Text(original ? '收起原图' : '查看原图'),
                ),
              if (original)
                TextButton(
                  onPressed: () {
                    final scale = transform.value.getMaxScaleOnAxis();
                    final center = viewerKey.currentContext!.size!.center(
                      Offset.zero,
                    );
                    final factor = (32 / scale).clamp(1.0, 2.0);
                    transform.value = Matrix4.identity()
                      ..translateByDouble(center.dx, center.dy, 0, 1)
                      ..scaleByDouble(factor, factor, 1, 1)
                      ..translateByDouble(-center.dx, -center.dy, 0, 1)
                      ..multiply(transform.value);
                  },
                  child: const Text('放大'),
                ),
              if (original)
                TextButton(
                  onPressed: () => transform.value = Matrix4.identity(),
                  child: const Text('还原'),
                ),
            ],
          ),
        ],
      );
    },
  );
}

Future<void> _videoViewer(
  BuildContext context,
  Uri url,
  bool Function() here,
  bool probe,
  Future<bool> Function() authorized,
) async {
  final controller = VideoPlayerController.networkUrl(url);
  Route<void>? dialog;
  bool invalid = false;
  void stop() {
    invalid = true;
    unawaited(controller.pause());
    final route = dialog;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
  }

  final lifecycle = AppLifecycleListener(onInactive: stop);
  final watch = Timer.periodic(const Duration(milliseconds: 100), (_) {
    if (!here() && !invalid) stop();
  });
  try {
    await controller.initialize().timeout(const Duration(seconds: 15));
    if (controller.value.size.isEmpty ||
        controller.value.duration <= Duration.zero) {
      throw StateError('format');
    }
    if (!here() ||
        !await authorized() ||
        !here() ||
        !context.mounted ||
        invalid) {
      throw StateError('session');
    }
    if (probe) {
      await controller.setVolume(0);
      await controller.play();
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (invalid || !here() || controller.value.hasError) {
          throw StateError('video');
        }
        if (controller.value.position > Duration.zero) return;
      }
      throw StateError('decode');
    } else {
      double? preview;
      bool seeking = false;
      bool active() => !invalid && here() && dialog?.isCurrent == true;
      String clock(Duration time) =>
          '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';
      final route = DialogRoute<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: controller.value.aspectRatio,
                    child: VideoPlayer(controller),
                  ),
                  ValueListenableBuilder(
                    valueListenable: controller,
                    builder: (_, v, _) {
                      final end = v.duration.inMicroseconds.toDouble();
                      final position =
                          preview ??
                          v.position.inMicroseconds.clamp(0, end).toDouble();
                      if (v.hasError || end <= 0) {
                        return const Text('视频无法播放，请关闭后重试');
                      }
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Slider(
                            value: position,
                            max: end,
                            semanticFormatterCallback: (x) =>
                                clock(Duration(microseconds: x.round())),
                            onChanged: seeking
                                ? null
                                : (x) {
                                    if (active()) {
                                      update(() => preview = x);
                                    }
                                  },
                            onChangeEnd: (x) async {
                              if (!active() || seeking) return;
                              update(() => seeking = true);
                              try {
                                final resume = controller.value.isPlaying;
                                if (resume) await controller.pause();
                                if (!active()) return;
                                await controller.seekTo(
                                  Duration(microseconds: x.round()),
                                );
                                if (resume && active() && x < end) {
                                  await controller.play();
                                }
                              } catch (_) {
                                if (active()) stop();
                              } finally {
                                if (ctx.mounted && !invalid) {
                                  update(() {
                                    preview = null;
                                    seeking = false;
                                  });
                                }
                              }
                            },
                          ),
                          Text(
                            '${clock(Duration(microseconds: position.round()))} / ${clock(v.duration)}',
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            actions: [
              ValueListenableBuilder(
                valueListenable: controller,
                builder: (_, v, _) => TextButton(
                  onPressed: seeking || v.hasError
                      ? null
                      : () async {
                          if (!active()) return;
                          try {
                            if (controller.value.isPlaying) {
                              await controller.pause();
                            } else {
                              await controller.play();
                            }
                          } catch (_) {
                            if (active()) stop();
                          }
                        },
                  child: Text(v.isPlaying ? '暂停' : '播放'),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
      );
      dialog = route;
      await Navigator.of(context, rootNavigator: true).push(route);
      invalid = true;
      await controller.pause();
      await route.completed;
    }
  } finally {
    invalid = true;
    watch.cancel();
    lifecycle.dispose();
    await controller.dispose();
  }
}
