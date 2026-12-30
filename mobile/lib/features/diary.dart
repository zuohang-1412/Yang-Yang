import 'expiry.dart';
import "home_widgets.dart";
import 'family/presentation/wishes.dart';
import 'interests.dart';
import 'envelope.dart';
import "family_permissions.dart";
import 'memory_search.dart';
import 'legacy.dart';
import 'chat_service.dart' show chatClientFactory;

import 'dart:io' show Platform;

import 'artwork.dart';
import 'media_redaction.dart';
import 'short_clips.dart';
import 'photo_copies.dart';

import 'package:go_router/go_router.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'clip_viewer.dart';
import 'growth_movie.dart';

import 'dart:ui' as ui;
import 'dart:async';

import 'first_moments.dart';

import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'reminders.dart'
    show vault, sampleText, cancelTodoReminder, todoReminders, todoReminderKey;

import 'package:file_selector/file_selector.dart';

import 'dart:convert';

import 'offline_record.dart';
import 'moment.dart';
import 'family_space.dart';
import '../api/client.g.dart';
import '../api/transport.dart';
import 'moment_record.dart';
import '../app/design.dart';
import 'todo.dart';
import 'receipt.dart';
import 'child_home.dart';
import 'task_week.dart';
import 'course_schedule.dart';
import 'anniversary.dart';
import 'archive_marks.dart';
import 'visibility.dart';
import 'delete_dialog.dart';
import 'nas_store.dart';
import 'diary_store.dart';
import 'account_storage.dart' show accountStorage;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';
import 'identity/presentation/devices.dart';
import 'identity/presentation/profile_avatar.dart';
import 'identity/data/local_profile.dart';

part 'foreground.dart';
part 'diary_share.dart';
part 'child_works.dart';
part 'excerpts.dart';
part 'focus_review.dart';
part 'moment_cards.dart';
part 'care/presentation/care_moments.dart';
part 'moment_media.dart';
part 'on_this_day.dart';
part 'archive_view.dart';
part 'photo_sync.dart';
part 'couple.dart';
part 'future_letter.dart';
part 'diary_original.dart';

DateTime? recordDay(Map<String, dynamic> row) => DateTime.tryParse(
  (row['occurredAt'] ??
          (row['kind'] == '日程' ? row['starts'] : null) ??
          row['time'])
      .toString(),
)?.toLocal();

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

class DiaryLeaveGuard {
  final writing = ValueNotifier(false);
  void Function(MomentKind, bool)? open;
  bool Function()? back;
  Future<bool> Function()? check;
}

class Diary extends ConsumerStatefulWidget {
  const Diary({
    this.embedded = false,
    this.guard,
    this.initialView = DiaryView.write,
    this.archive = false,
    this.trash = false,
    super.key,
  });
  final bool embedded;
  final DiaryLeaveGuard? guard;
  final DiaryView initialView;
  final bool archive, trash;
  @override
  ConsumerState<Diary> createState() => _DiaryState();
}

class _DraftMedia {
  const _DraftMedia.photo(String data)
    : photo = data,
      clip = null,
      cover = null;
  const _DraftMedia.video(StagedClip video, this.cover)
    : clip = video,
      photo = null;

  final String? photo;
  final StagedClip? clip;
  final Uint8List? cover;
}

class _DiaryState extends ConsumerState<Diary> with WidgetsBindingObserver {
  late final updates = ref.read(_updatesProvider);
  void redrawUpdates() => setState(() {});
  bool readingNote = false;
  final title = TextEditingController();
  final body = TextEditingController(), subject = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  late DiaryView _view = widget.initialView;
  DiaryView get view => _view;
  set view(DiaryView next) {
    if (next != DiaryView.history) {
      _care.clear(keepFilter: next == DiaryView.write);
    }
    _view = next;
    if (serverRecordsEnabled) {
      widget.guard?.writing.value = next == DiaryView.write;
    }
  }

  (MomentKind, bool)? _pendingOpen;
  final _anniversaryKey = GlobalKey<AnniversariesState>();
  List<SpecialDay> _specialDays = const [];
  int _dateRequest = 0;

  late final _care = _CareTimeline(this);

  void _refreshOverview() {
    _care.refreshIfVisible();
    unawaited(_refreshTasks());
    unawaited(_refreshDates());
    unawaited(_refreshEnvelopes());
  }

  Future<void> _refreshDates() async {
    final id = owner;
    if (!modern ||
        id == null ||
        view != DiaryView.history ||
        category != MomentKind.all) {
      return;
    }
    final request = ++_dateRequest;
    bool current() =>
        active &&
        owner == id &&
        request == _dateRequest &&
        view == DiaryView.history;
    try {
      final repo = ref.read(identityProvider);
      await checkArchive(repo, id);
      if (!current()) return;
      final dates = await specialDays(id);
      if (current()) setState(() => _specialDays = dates);
    } catch (_) {
      if (current()) setState(() => _specialDays = const []);
    }
  }

  List<LetterInfo> _envelopes = const [];
  int _envelopeRequest = 0;

  Future<void> _refreshEnvelopes() async {
    final id = owner;
    if (!modern ||
        id == null ||
        category != MomentKind.all ||
        view != DiaryView.history) {
      return;
    }
    final ticket = ++_envelopeRequest;
    bool current() =>
        active &&
        owner == id &&
        ticket == _envelopeRequest &&
        category == MomentKind.all &&
        view == DiaryView.history;
    try {
      // The overview only needs the account's envelope metadata.
      final result = await ref
          .read(identityProvider)
          .authenticatedOwner(id, (api, token) => api.privateLetters(token));
      if (current()) setState(() => _envelopes = result.items);
    } catch (_) {
      if (current() && _envelopes.isNotEmpty) {
        setState(() => _envelopes = const []);
      }
    }
  }

  var _lettersKey = GlobalKey<_LettersState>();
  List<TodoRow> _tasks = const [];
  int _taskRequest = 0;
  Set<String> _remindedTasks = const {};

  Future<void> _refreshTasks() async {
    final id = owner;
    if (!modern ||
        !widget.embedded ||
        id == null ||
        view != DiaryView.history) {
      return;
    }
    final request = ++_taskRequest;
    try {
      final data = await todoRows(id);
      final pending = await todoReminders(pendingOnly: true);
      if (active &&
          request == _taskRequest &&
          owner == id &&
          view == DiaryView.history) {
        setState(() {
          _tasks = data;
          _remindedTasks = {
            for (final row in data)
              if (row.due > DateTime.now().millisecondsSinceEpoch &&
                  pending[todoReminderKey(id, row.id)] == row.due)
                row.id,
          };
        });
      }
    } catch (_) {
      if (active &&
          request == _taskRequest &&
          owner == id &&
          view == DiaryView.history) {
        setState(() {
          _tasks = const [];
          _remindedTasks = const {};
          status = '暂时无法读取待办，请稍后打开待办重试';
        });
      }
    }
  }

  // Category selection always stays on the history screen. Only the
  // explicit New menu requests a composer.
  Future<void> _open(
    MomentKind target,
    bool create, {
    bool reset = true,
    MomentSharing? nextSharing,
  }) async {
    if (!active || busy || !modern || view == DiaryView.write || _leaving) {
      return;
    }
    if (owner == null) {
      _pendingOpen = (target, create);
      return;
    }
    if (view == DiaryView.history &&
        category == target &&
        !reset &&
        !create &&
        (nextSharing == null || nextSharing == sharing)) {
      return;
    }
    _leaving = true;
    try {
      if (!await _leave() || !mounted || !active || busy) return;
      FocusScope.of(context).unfocus();
      if (create) {
        _show(DiaryView.write, kindToCreate: target);
        return;
      }
      if (view != DiaryView.history) _show(DiaryView.history);
      if (reset) {
        sharing = MomentSharing.all;
      } else if (nextSharing != null) {
        sharing = nextSharing;
      }
      if (target == MomentKind.all && reset) {
        search = '';
        day = DateUtils.dateOnly(DateTime.now());
      }
      if (target == MomentKind.letter) {
        _envelopeRequest++;
        _envelopes = const [];
      }
      if (target == MomentKind.anniversary) {
        _dateRequest++;
        _specialDays = const [];
      }
      chooseCategory(target);
      if (target != MomentKind.all) _care.refreshIfVisible();
      if (target == MomentKind.all) {
        _refreshOverview();
      } else if (target == MomentKind.todo && sharing == MomentSharing.sent) {
        unawaited(_refreshTasks());
      }
    } finally {
      _leaving = false;
    }
  }

  void _followDay(DateTime selected) {
    if (!active) return;
    final created = _specialComposer;
    setState(() {
      search = '';
      if (day != null) day = DateUtils.dateOnly(selected);
      if (created != null) {
        category = created;
        sharing = MomentSharing.all;
        _resetComposer();
      }
    });
    if (created != null) _show(DiaryView.history);
  }

  Future<void> _completeTask(TodoRow task) async {
    final id = owner;
    if (id == null || busy || !active) return;
    setState(() => busy = true);
    try {
      await markTodo(
        id,
        task.id,
        DateTime.now().millisecondsSinceEpoch,
        () async =>
            await ref.read(identityProvider).diaryOwner() == id &&
            active &&
            owner == id,
        expectedPast: task.past,
      );
      await cancelTodoReminder(id, task.id);
    } catch (_) {
      if (active && owner == id) setState(() => status = '未能更新待办，请重新查看');
    } finally {
      if (active && owner == id) {
        await _refreshTasks();
        if (active) setState(() => busy = false);
      }
    }
  }

  String? owner, selected;
  final members = <String, String>{};
  String? get family => selected?.split(':')[1];
  LocalFamily? exportHome;
  Future<List<LocalFamily>> _homes() => ref
      .read(identityProvider)
      .authenticated((api, t) async => (await api.localFamilies(t)).items);

  Future<LocalFamily> _fresh(String id, [LocalFamily? prior]) async {
    final found = (await _homes()).singleWhere((h) => h.familyId == id);
    if (prior != null &&
        (prior.member != found.member || prior.name != found.name)) {
      throw StateError('membership');
    }
    return found;
  }

  Future<void> chooseMembers() async {
    final stillHere = captureVisit();

    setState(() {
      busy = true;
      members.clear();
      status = '正在读取家庭名单…';
    });
    try {
      final homes = await ref
          .read(identityProvider)
          .authenticated((api, token) => api.myRosters(token));
      if (!stillHere()) return;
      for (final home in homes.items) {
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
  final scroll = ScrollController(keepScrollOffset: false);
  void select(Map<String, dynamic>? row) {
    setState(() {
      event = null;
      view = DiaryView.write;
      clearDetails();
      editing = row;
      selected = row?['memberKey'];
      body.text = row?['draft'] ?? row?['body'] ?? '';
      subject.text = row?['subject'] ?? '';
      date = row?['date'] ?? false;
      if (serverRecordsEnabled && row != null) {
        kind = row['kind'] as String? ?? '日记';
        title.text = row['title'] as String? ?? '';
        if (kind != '日程') event = recordDay(row);
        detail.text = switch (kind) {
          '日程' =>
            (row['starts'] as String?) ??
                minuteLabel(recordDay(row) ?? DateTime.now()),
          '购物清单' => (row['shopping'] as Map).keys.join('\n'),
          '账目' => momentAmount(row['cents'] as int).substring(1),
          '健康' => row['temperature'].toString(),
          _ => row['place'] as String? ?? '',
        };
      }
      backup = row?['backup'] ?? false;
      _initialForm = _form;
      status = row?['draft'] == null ? '' : '已恢复旧版草稿，请核对下方最新正文';
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  String status = '正在打开…';
  final detail = TextEditingController();
  String videoStatus = '';
  String? photo;
  final _media = <_DraftMedia>[];
  int _mediaRevision = 0;
  String? _mediaProgress;
  (String, String, String, DateTime?)? _initialForm;
  (String, String, String, DateTime?) get _form =>
      (title.text, body.text, detail.text, event);
  bool get _changed =>
      _media.isNotEmpty ||
      photo != null ||
      _form != (_initialForm ?? ('', '', '', null));
  bool _leaving = false;

  bool _back() {
    if (!serverRecordsEnabled) return false;
    if (view == DiaryView.anniversaries) {
      if (!busy) _show(DiaryView.history);
      return true;
    }
    if (view != DiaryView.write) return false;
    unawaited(_cancelCompose());
    return true;
  }

  Future<void> _cancelCompose() async {
    if (!active || _leaving || busy) return;
    _leaving = true;
    try {
      if (!await _leave() || !active || busy) return;
      // The list and composer can share a GlobalKey when returning to the
      // same category. A discarded letter must not reattach its controller.
      if (_specialComposer == MomentKind.letter) {
        _lettersKey = GlobalKey<_LettersState>();
      }
      _resetComposer();
      _show(DiaryView.history);
    } finally {
      _leaving = false;
    }
  }

  void _resetComposer() {
    if (_specialComposer == MomentKind.care) _care.resetDraft();
    clearDetails();
    body.clear();
    subject.clear();
    members.clear();
    selected = null;
    event = null;
    editing = null;
    date = false;
    backup = false;
    status = '';
    _initialForm = null;
  }

  void _clearMedia() {
    _mediaRevision++;
    _mediaProgress = null;
    for (final item in _media) {
      unawaited(item.clip?.close());
    }
    _media.clear();
  }

  void clearDetails() {
    readingNote = false;
    title.clear();
    _clearMedia();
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
      loadBytes: owner == null || row['author'] != owner
          ? null
          : (full) async {
              final account = owner!;
              if (!full) return (await originalFor(account, row, '照片'))?.thumb;
              return preferred(account, row, '照片', active);
            },
      opened: () {
        if (active() && owner != null) {
          unawaited(
            recordMediaOpen(owner!, row, true).catchError((Object _) {}),
          );
        }
      },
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
        final data = await readPhoto(XFile.fromData(bytes), journal: true);
        if (current() &&
            await ref.read(identityProvider).diaryOwner() == account &&
            current()) {
          setState(() {
            photo = data;
            status = serverRecordsEnabled ? '' : '保存后原图仅留在本机';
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
      if (here()) {
        setState(() {
          status = '清单有变化，请重新打开核对';
          if (modern) syncStatus[row['id']] = status;
        });
      }
    } finally {
      if (here()) setState(() => busy = false);
    }
  }

  String? albumPerson;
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
        if (canTagInFamily(row, h.familyId))
          for (final p in h.people)
            if (!serverRecordsEnabled || p.child)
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

          if (!modern) day = null;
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

  bool journalOnly = false, syncOptions = false;
  MomentKind category = MomentKind.all;
  MomentSharing sharing = MomentSharing.all;
  bool get album => category == MomentKind.album;
  bool get modern =>
      serverRecordsEnabled && !journalOnly && !showArchive && !widget.trash;

  void chooseCategory(MomentKind next) {
    setState(() {
      if (next != MomentKind.album) albumPerson = null;
      if (next == MomentKind.care) {
        sharing = MomentSharing.all;
      } else {
        _care.selected = null;
      }
      category = next;
      expandedStory = null;
      closeTags();
      clearExport();
      status = '';
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  String search = '';
  var todoKey = GlobalKey<TodosState>();
  Future<bool> _leave() async {
    if (busy ||
        _care.saving ||
        todoKey.currentState?.saving == true ||
        _anniversaryKey.currentState?.saving == true ||
        _lettersKey.currentState?.saving == true) {
      return false;
    }
    final hasDraft =
        _care.hasDraft ||
        (todoKey.currentState?.hasDraft ?? false) ||
        (_anniversaryKey.currentState?.hasDraft ?? false) ||
        (_lettersKey.currentState?.hasDraft ?? false);
    if (!hasDraft) {
      if (serverRecordsEnabled && view == DiaryView.write) {
        if (!_changed) return true;
      } else if (body.text.isEmpty &&
          !date &&
          event == null &&
          !backup &&
          subject.text.isEmpty &&
          detail.text.isEmpty &&
          photo == null &&
          editing == null) {
        return true;
      }
    }
    return confirmDiscardRecord(context);
  }

  DialogRoute<String>? searchDialog;

  Future<void> _search() async {
    var query = search;
    final route = searchDialog = DialogRoute<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('搜索当前时光'),
        content: TextFormField(
          initialValue: query,
          enableIMEPersonalizedLearning: false,
          autofocus: true,
          enableSuggestions: false,
          autocorrect: false,
          onChanged: (v) => query = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: InputDecoration(
            hintText: switch (category) {
              MomentKind.letter => '搜拆信日期、编号或状态',
              MomentKind.care => '搜孩子、照护内容或记录人',
              MomentKind.todo => '搜待办标题',
              MomentKind.anniversary => '搜纪念日名称或日期',
              _ => '搜标题、地点、商品、金额或分享人',
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, query),
            child: const Text('搜索'),
          ),
        ],
      ),
    );
    final result = await Navigator.of(context, rootNavigator: true).push(route);
    if (searchDialog != route) return;
    searchDialog = null;
    if (active && owner != null && result != null) {
      setState(() {
        search = result.trim();
      });
      if (scroll.hasClients) scroll.jumpTo(0);
    }
  }

  void _show(DiaryView next, {MomentKind? kindToCreate}) {
    FocusScope.of(context).unfocus();
    if (scroll.hasClients) scroll.jumpTo(0);
    closeArchive();
    unawaited(refreshArchive());
    setState(() {
      // Continue an unfinished entry unchanged. A fresh entry can start in the
      // category the person is already browsing.
      if (next == DiaryView.write &&
          modern &&
          editing == null &&
          body.text.isEmpty &&
          detail.text.isEmpty &&
          photo == null &&
          event == null &&
          subject.text.isEmpty &&
          selected == null) {
        readingNote = false;
        final target = kindToCreate ?? category;
        if (target == MomentKind.todo) todoKey = GlobalKey<TodosState>();
        date = target == MomentKind.date;
        kind = switch (target) {
          MomentKind.date || MomentKind.all => '日记',
          MomentKind.album => '时光日记',
          _ => target.label,
        };
        status = '';
      }
      view = next;
      syncOptions = false;
      clearFamilyTimeline();
    });
    if (_specialComposer == MomentKind.care) unawaited(_care.refresh());
    if (next == DiaryView.history) {
      unawaited(refreshFamilyTimeline());
      _refreshOverview();
    }
  }

  String kind = '日记';
  bool date = false, backup = false, busy = false;
  List<Map<String, dynamic>> entries = [];
  @override
  void initState() {
    super.initState();
    widget.guard?.check = _leave;
    widget.guard?.back = _back;
    widget.guard?.open = _open;
    if (modern && widget.embedded) day = DateUtils.dateOnly(DateTime.now());
    updates.attached = this;
    IdentityRepository.sessionRevision.addListener(lock);
    WidgetsBinding.instance.addObserver(this);
    familyTimelineTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      _checkMidnight();
      unawaited(refreshFamilyTimeline());
    });
    load();
  }

  DateTime _today = DateUtils.dateOnly(DateTime.now());

  void _checkMidnight() {
    if (!active || !modern) return;
    final now = DateUtils.dateOnly(DateTime.now());
    if (DateUtils.isSameDay(_today, now)) return;
    setState(() {
      if (DateUtils.isSameDay(day, _today)) day = now;
      _today = now;
    });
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
            title: Text(serverRecordsEnabled && date ? '约会时间' : '补记发生时间'),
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

  void _filterDay(DateTime? selected) {
    if (!active || owner == null || busy || view != DiaryView.history) return;
    setState(() {
      day = selected;
      expandedStory = null;
      closeTags();
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  Future<void> pickDay() async {
    final stillHere = captureVisit();

    final picked = await pickRecordDate(context, day ?? DateTime.now());
    if (stillHere() && owner != null && picked != null) {
      setState(() {
        day = picked;
      });
      if (scroll.hasClients) scroll.jumpTo(0);
    }
  }

  ModalRoute<LocalFamily>? familyDialog;
  void _clearSearch() {
    final query = searchDialog;
    searchDialog = null;
    if (query != null && query.isActive) query.navigator?.removeRoute(query);
    search = '';
  }

  void lock() {
    _care.clear();
    _clearSearch();
    albumPerson = null;
    syncOptions = false;
    category = MomentKind.all;
    sharing = MomentSharing.all;
    clearExport();
    closeTags();
    final audience = audienceDialog;
    if (audience != null && audience.isActive) {
      audience.navigator?.removeRoute(audience);
    }
    final picker = familyDialog;
    if (picker != null && picker.isActive) {
      picker.navigator?.removeRoute(picker);
    }
    updates.invalidate();
    exportHome = null;
    reception = '';
    clearFamilyTimeline();
    final share = shareDetailsDialog;
    if (share != null && share.isActive) share.navigator?.removeRoute(share);
    final preview = syncDialog;
    if (preview != null && preview.isActive) {
      preview.navigator?.removeRoute(preview);
    }
    pendingStop = false;
    syncStatus.clear();
    shareStates.clear();
    final dialog = eventDialog;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
    day = null;

    selected = null;
    members.clear();
    clearDetails();
    body.clear();
    subject.clear();
    event = null;
    setState(() {
      owner = null;
      _envelopeRequest++;
      _envelopes = const [];
      _tasks = const [];
      _remindedTasks = const {};
      _dateRequest++;
      _specialDays = const [];
      _pendingOpen = null;
      _taskRequest++;
      showArchive = false;
      marks = null;
      editing = null;
      entries = [];
      status = '账号已变化，请重新打开';
    });
  }

  @override
  void dispose() {
    _clearMedia();
    title.dispose();
    if (widget.guard?.open == _open) widget.guard?.open = null;
    if (widget.guard?.back == _back) widget.guard?.back = null;
    if (widget.guard?.check == _leave) widget.guard?.check = null;
    if (updates.attached == this) updates.attached = null;
    IdentityRepository.sessionRevision.removeListener(lock);
    WidgetsBinding.instance.removeObserver(this);
    _care.dispose();
    familyTimelineTimer?.cancel();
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
            eligiblePhoto(r, owner!, null),
      )
      .toList();
  final exportIds = <String>{};
  StoryPlan? preview;
  int generation = 0;
  void clearExport() {
    generation++;
    exportHome = null;
    selectedPhotos.clear();
    exportIds.clear();
    preview = null;
  }

  Future<void> prepareExport(StoryPlan? confirmed) async {
    final id = owner!;
    final here = captureVisit();
    final ticket = ++generation;
    bool valid() => here() && owner == id && ticket == generation;
    final groups = entries
        .where((r) => exportIds.contains(r['id']))
        .map((r) => r['journalFamily'] as String?)
        .toSet();
    if (groups.length != 1) {
      setState(() => status = '请把个人记录和各家的旧记录分开导出。');
      return;
    }
    final group = groups.single;
    Future<bool> verify() async {
      if (!valid() ||
          await ref.read(identityProvider).diaryOwner() != id ||
          !valid()) {
        return false;
      }
      if (group != null) await _fresh(group, exportHome);
      return valid();
    }

    setState(() => busy = true);
    try {
      if (group != null) {
        final h = await _fresh(group, confirmed == null ? null : exportHome);
        if (!valid()) return;
        exportHome = h;
      } else {
        exportHome = null;
      }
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
        exportHome?.familyId,
        exportHome?.member,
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
      if (here() && owner == id) {
        clearExport();
        status = '导出未完成，请检查所选文件夹有无残留，再核对权限和空间';
      }
    } finally {
      if (here()) setState(() => busy = false);
    }
  }

  // The selected household exists only for this media operation.
  Future<void> photos(
    Map<String, dynamic>? row, {
    bool video = false,
    bool history = false,
    bool couple = false,
    _FamilyMedia? received,
  }) async {
    if (serverRecordsEnabled) return manageMedia(row);
    final account = owner;
    if (!active || busy || account == null) return;
    final here = captureVisit();
    final snapshot = history ? activePhotos() : null;
    // Legacy offline sharing re-encodes a preview before upload. It cannot
    // provide the account service with the original's permission history.
    if (!video &&
        [?row, ...?snapshot].any(
          (r) =>
              r['photo'] != null &&
              entries.any(
                (e) =>
                    e['photo'] == r['photo'] &&
                    (e['journalFamily'] != null || e['memberKey'] != null),
              ),
        )) {
      setState(() => status = '已标记的照片请在账号版相册逐人核对后分享。');
      return;
    }
    if (history &&
        (snapshot!.isEmpty || snapshot.length != selectedPhotos.length)) {
      return;
    }
    setState(() {
      busy = true;
      status = '';
    });
    try {
      final repo = ref.read(identityProvider);
      List<LocalFamily> available;
      try {
        available = await _homes();
      } on ApiFailure catch (e) {
        // A read-only visit may reuse the previous offline lease. A new
        // share always needs a current roster and an explicit destination.
        if (e.code != 'network' || row != null || history || couple) rethrow;
        if (await repo.diaryOwner() != account || !mounted || !here()) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                _Photos(video, account, repo, null, null, here, null),
          ),
        );
        return;
      }
      final homes = available
          .where(
            (h) =>
                (row == null || canShareIn(row, h.familyId)) &&
                (snapshot == null ||
                    snapshot.every(
                      (r) => eligiblePhoto(r, account, h.familyId),
                    )),
          )
          .toList();
      if (!mounted || !here()) return;
      if (homes.isEmpty) {
        status = '暂无可分享的家庭，请先在「家人」核对关系。';
        return;
      }
      final target = received != null
          ? homes.singleWhere(
              (h) =>
                  h.familyId == received.family && h.member == received.member,
            )
          : await showDialog<LocalFamily>(
              context: context,
              builder: (c) {
                familyDialog = ModalRoute.of<LocalFamily>(c);
                return SimpleDialog(
                  title: Text(row == null ? '查看哪一家的共享内容？' : '选择本次分享的家庭'),
                  children: [
                    for (final h in homes)
                      SimpleDialogOption(
                        onPressed: () => Navigator.pop(c, h),
                        child: Text(
                          '${h.name} · ${h.familyId.substring(0, 8)}',
                        ),
                      ),
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消'),
                    ),
                  ],
                );
              },
            );
      familyDialog = null;
      if (target == null || !here()) return;
      final h = await _fresh(target.familyId, target);
      if (!here() ||
          await ref.read(identityProvider).diaryOwner() != account ||
          !mounted ||
          !here()) {
        return;
      }
      if (!couple) {
        await openAttachments(account, h.familyId, h.member);
      }
      if (!here() || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => couple
              ? _Couple(repo, h, row, here)
              : _Photos(video, account, repo, h, row, here, snapshot),
        ),
      );
      if (here()) selectedPhotos.clear();
    } catch (_) {
      if (here()) status = '无法核对本次分享的家庭，请联网重试。';
    } finally {
      familyDialog = null;
      if (here()) setState(() => busy = false);
    }
  }

  bool Function() captureVisit() =>
      () => active;
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;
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
          entries = rows;
          status = '';
        });
        if (_pendingOpen case final request?) {
          _pendingOpen = null;
          _open(request.$1, request.$2);
        }
        unawaited(refreshArchive());
        unawaited(refreshFamilyTimeline());
        _refreshOverview();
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
    final ok = serverRecordsEnabled
        ? await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('永久删除这条记录？'),
              content: Text(
                MomentKind.of(row) == MomentKind.album
                    ? '删除后无法恢复，关联的分享也会停止。系统相册和已另存的副本不受影响。旧版分享请在时光中选择「所有日期」和「我分享的」后单独停止。'
                    : '这条记录及其草稿将永久删除，关联的分享也会停止。删除后无法恢复。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                TextButton(
                  style: TextButton.styleFrom(foregroundColor: Leaf.clay),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('永久删除'),
                ),
              ],
            ),
          )
        : await confirmRemoval(
            context,
            impact,
            preview: row['kind'] == '时光日记'
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(storyLabel(row)),
                      ?previewOf(row, stillHere),
                    ],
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
        trashDays: serverRecordsEnabled ? 0 : days,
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
          if (serverRecordsEnabled) {
            clearFamilyTimeline();
          }
          status = serverRecordsEnabled ? '已删除' : '已移入本机回收站';
        });
        await flushStops(id);
        if (serverRecordsEnabled) unawaited(refreshFamilyTimeline());
      }
    } catch (_) {
      if (stillHere()) {
        const failure = '删除未完成，请重新打开核对';
        setState(() => status = failure);
        if (modern && mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text(failure)));
        }
      }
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
      final pending = await pendingLifeStops(id);
      for (final item in pending.entries) {
        if (!stillHere()) return;
        try {
          await repo.authenticated((api, t) {
            if (!stillHere()) throw StateError('session');
            return api.stopLife(
              StopLife(
                author: id,
                record: item.key,
                shareGeneration: item.value,
              ),
              t,
            );
          });
        } on ApiFailure catch (issue) {
          // A newer share must never be withdrawn by an older queued stop.
          if (issue.code != 'share_changed') rethrow;
        }
        if (!stillHere()) return;
        await pendingLife(id, complete: item.key);
      }
      if (stillHere()) setState(() => pendingStop = false);
    } catch (_) {
      if (stillHere()) setState(() => pendingStop = true);
    }
  }

  static const shareNeedsDevice = '本机尚未开通分享，请先验证设备。';
  String syncFailure(Object error, String fallback) =>
      error is ApiFailure && error.code == 'trusted_device_required'
      ? shareNeedsDevice
      : fallback;

  void openSharingDevice() {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const Devices()));
  }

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
      if (!stillHere()) return;
      final data = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.memberGrants(t));
      if (!mounted || !stillHere()) return;
      final rows = data.items;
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

  Timer? familyTimelineTimer;
  List<LifeItem> familyTimeline = const [];
  List<_FamilyMedia> familyMedia = const [];
  int familyTimelineEpoch = 0;
  bool readingFamilyTimeline = false;
  Set<String> workGrants = {};
  final shareStates = <String, LifeShareState>{};

  void clearFamilyTimeline() {
    closeSharedClip();
    familyTimelineEpoch++;
    readingFamilyTimeline = false;
    familyTimeline = const [];
    familyMedia = const [];
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      setState(_care.clear);
    }
    if (state != AppLifecycleState.resumed &&
        (searchDialog != null || search.isNotEmpty)) {
      setState(_clearSearch);
    }
    if (state == AppLifecycleState.resumed) {
      _checkMidnight();
      _refreshOverview();
      unawaited(refreshFamilyTimeline());
    } else if (familyTimeline.isNotEmpty ||
        familyMedia.isNotEmpty ||
        readingFamilyTimeline) {
      setState(clearFamilyTimeline);
    }
  }

  Future<void> refreshFamilyTimeline() async {
    final id = owner;
    final state = WidgetsBinding.instance.lifecycleState;
    if (id == null ||
        !active ||
        view != DiaryView.history ||
        (state != null && state != AppLifecycleState.resumed) ||
        !updates.unlocked() ||
        readingFamilyTimeline) {
      return;
    }
    final generation = familyTimelineEpoch;
    bool current() =>
        active &&
        owner == id &&
        view == DiaryView.history &&
        familyTimelineEpoch == generation &&
        updates.unlocked();
    readingFamilyTimeline = true;
    try {
      final board = await ref
          .read(identityProvider)
          .authenticated((api, t) => api.lifeBoard(t))
          .timeout(const Duration(seconds: 4));
      if (!current()) return;
      final families = board.scopes
          .where((scope) => scope.account == id && scope.enabled)
          .map((scope) => scope.family)
          .toSet();
      final states = {for (final share in board.shares) share.record: share};
      final allowed = <(String, String), LifeItem>{};
      for (final item in board.items) {
        if (families.contains(item.family) &&
            (item.incoming || states[item.record]?.stopped != true)) {
          allowed[(item.family, item.record)] = item;
        }
      }
      final next = allowed.values.toList();
      final grants = board.workGrants.map((g) => g.record).toSet();
      if (grants.length != workGrants.length ||
          !grants.containsAll(workGrants) ||
          states.length != shareStates.length ||
          states.values.any((share) {
            final old = shareStates[share.record];
            return old?.stopped != share.stopped ||
                old?.shareGeneration != share.shareGeneration;
          }) ||
          next.length != familyTimeline.length ||
          !next.asMap().entries.every(
            (entry) =>
                jsonEncode(entry.value.toJson()) ==
                jsonEncode(familyTimeline[entry.key].toJson()),
          )) {
        setState(() {
          workGrants = grants;
          shareStates
            ..clear()
            ..addAll(states);
          familyTimeline = next;
        });
      }
      if (serverRecordsEnabled && widget.embedded) {
        final media =
            await _incomingMedia(
              ref.read(identityProvider),
              id,
              board.scopes,
            ).timeout(
              const Duration(seconds: 4),
              onTimeout: () => const <_FamilyMedia>[],
            );
        if (current() &&
            (media.length != familyMedia.length ||
                !media.asMap().entries.every(
                  (e) => familyMedia[e.key] == e.value,
                ))) {
          setState(() => familyMedia = media);
        }
      }
    } catch (_) {
      if (current() && (familyTimeline.isNotEmpty || familyMedia.isNotEmpty)) {
        setState(() {
          familyTimeline = const [];
          familyMedia = const [];
        });
      }
    } finally {
      if (active && familyTimelineEpoch == generation) {
        readingFamilyTimeline = false;
      }
    }
  }

  Future<void> showLife() async {
    final stillHere = captureVisit();
    final id = owner;
    if (id == null || busy || !stillHere()) return;
    setState(() {
      busy = true;
      reception = '';
    });
    try {
      setState(() => readingBoard = true);
      final repo = ref.read(identityProvider);
      final board = await repo.authenticated((api, t) => api.lifeBoard(t));
      if (!mounted || !stillHere()) return;
      readingBoard = false;
      final selected = await chooseLifeScope(
        context,
        board.scopes,
        id,
        (route) => syncDialog = route,
      );
      syncDialog = null;
      final scope = selected;
      if (!stillHere() || scope == null || scope.account != id) return;
      if (scope.enabled) setState(clearFamilyTimeline);
      final request = LifeScope.fromJson({
        ...scope.toJson(),
        'enabled': !scope.enabled,
      });
      final result = await repo.authenticated(
        (api, t) => api.changeLifeScope(request, t),
      );
      if (stillHere()) {
        setState(() => reception = result.enabled ? '新收到的家人日记会显示在时光' : '已暂停接收');
        unawaited(refreshFamilyTimeline());
      }
    } catch (error) {
      if (stillHere()) {
        setState(() => reception = syncFailure(error, '暂时无法更新接收设置，请重试'));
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

  void showFutureLetters() {
    final id = owner;
    if (id == null) return;
    final stillHere = captureVisit();
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('未来的信')),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  FutureLetters(
                    key: ValueKey(id),
                    owner: id,
                    current: stillHere,
                    expandedInitially: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void selectHistoryMode({bool photos = false, bool archive = false}) {
    setState(() {
      clearExport();

      day = null;
      expandedStory = null;
      closeTags();
      journalOnly = false;
      selectedPhotos.clear();
      category = photos ? MomentKind.album : MomentKind.all;
      sharing = MomentSharing.all;
      showArchive = archive;
      _care.clear();
      search = '';
      status = '';
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  ModalRoute<Set<Audience>>? audienceDialog;
  Future<Set<Audience>?> pickRecipients(Map<Audience, String> options) async {
    if (options.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂时没有可分享的家人，记录仍仅自己可见。')));
      return null;
    }
    try {
      return await showModalBottomSheet<Set<Audience>>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) {
          audienceDialog = ModalRoute.of<Set<Audience>>(context);
          return _ShareRecipients(options: options);
        },
      );
    } finally {
      audienceDialog = null;
    }
  }

  ModalRoute<bool>? syncDialog;
  final syncStatus = <String, String>{};

  bool shareStopped(Map<String, dynamic> row) =>
      shareStates[row['id']]?.stopped ?? row['textSharingStopped'] == true;

  bool shareSent(Map<String, dynamic> row) =>
      !shareStopped(row) &&
      (shareStates.containsKey(row['id']) || row['textSharedVersion'] != null);

  int shareGeneration(String record, Map<String, dynamic>? row) =>
      shareStates[record]?.shareGeneration ?? row?['shareGeneration'] ?? 0;

  void applyShareState(String record, int generation, {required bool stopped}) {
    // A pending board response predating this receipt cannot change the status.
    familyTimelineEpoch++;
    readingFamilyTimeline = false;
    shareStates[record] = LifeShareState(
      record: record,
      stopped: stopped,
      shareGeneration: generation,
    );
    if (stopped) {
      familyTimeline = familyTimeline
          .where((item) => item.incoming || item.record != record)
          .toList();
    }
    syncStatus.remove(record);
  }

  Future<void> showShareDetails({
    required String record,
    required List<String> names,
    Map<String, dynamic>? row,
  }) async {
    final id = owner;
    final stillHere = captureVisit();
    if (id == null || busy || shareStates[record]?.stopped == true) return;
    final generation = shareGeneration(record, row);
    final update =
        row != null &&
        row['textSharedVersion'] is int &&
        row['textSharedVersion'] != (row['version'] ?? 0) &&
        row['draft'] == null;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        shareDetailsDialog = ModalRoute.of<String>(context);
        return _ShareSheet(
          title: '分享详情',
          subtitle: names.isEmpty ? '这条记录已分享。' : '已分享给${names.join('、')}',
          icon: Icons.ios_share_rounded,
          action: OutlinedButton(
            onPressed: () => Navigator.pop(context, 'stop'),
            style: OutlinedButton.styleFrom(foregroundColor: Leaf.clay),
            child: const Text('停止分享'),
          ),
          children: [
            if (update)
              TextButton(
                onPressed: () => Navigator.pop(context, 'update'),
                child: const Text('分享最新修改'),
              ),
          ],
        );
      },
    );
    shareDetailsDialog = null;
    if (!stillHere() || !mounted) return;
    if (action == 'update' && row != null) {
      await syncEntry(row);
      return;
    }
    if (action != 'stop') return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        syncDialog = ModalRoute.of<bool>(context);
        return AlertDialog(
          title: const Text('停止分享这条记录？'),
          content: const Text('家人将无法继续查看这条记录，已另存的副本会保留。以后可在「管理分享」中重新选择家人分享。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              style: TextButton.styleFrom(foregroundColor: Leaf.clay),
              child: const Text('确认停止分享'),
            ),
          ],
        );
      },
    );
    syncDialog = null;
    if (confirmed != true || !stillHere() || busy) return;
    setState(() => busy = true);
    try {
      final receipt = await ref
          .read(identityProvider)
          .authenticated(
            (api, t) => api.stopLife(
              StopLife(author: id, record: record, shareGeneration: generation),
              t,
            ),
          );
      if (receipt.record != record) throw StateError('stop receipt');
      if (!stillHere()) return;
      setState(
        () => applyShareState(record, receipt.shareGeneration, stopped: true),
      );
      // A receipt from the service is authoritative. Clear any local retry
      // without making successful revocation depend on the old local store.
      try {
        await rememberStoppedShare(
          id,
          record,
          receipt.shareGeneration,
          stillHere,
        );
        if (stillHere()) {
          for (final item in entries.where((r) => r['id'] == record)) {
            resetTextShare(item, receipt.shareGeneration);
          }
        }
      } catch (_) {}
      if (stillHere() && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已停止分享')));
      }
    } catch (error) {
      if (stillHere() && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(syncFailure(error, '暂时无法停止分享，请重试'))),
        );
      }
    } finally {
      if (stillHere()) setState(() => busy = false);
    }
  }

  ModalRoute<String>? shareDetailsDialog;

  Future<void> syncEntry(Map<String, dynamic> row) async {
    final stillHere = captureVisit();

    final id = owner;
    if (!stillHere() || busy || id == null || row['author'] != id) return;
    if (photoOnly(row) || row['draft'] != null) return;
    final key = row['id'] as String;
    final repo = ref.read(identityProvider);
    setState(() => busy = true);
    try {
      final restart = shareStopped(row);
      var generation = shareGeneration(key, row);
      if (restart && generation == 0) {
        // Records stopped before this version need the author's current receipt.
        final board = await repo.authenticated((api, t) => api.lifeBoard(t));
        if (!stillHere()) return;
        final state = board.shares.singleWhere((s) => s.record == key);
        if (!state.stopped || state.shareGeneration == 0) {
          unawaited(refreshFamilyTimeline());
          throw StateError('share changed');
        }
        generation = state.shareGeneration;
      }
      final fixed =
          row['journalFamily'] as String? ??
          row['memberKey']?.toString().split(':')[1];
      final options = await repo.authenticated(
        (api, t) => recipients(api, t, id, fixed),
      );
      if (!stillHere() || !mounted) return;
      final firstShare =
          restart || (row['recipients'] as List?)?.isNotEmpty != true;
      final people = firstShare
          ? await pickRecipients(options)
          : {
              for (final p in row['recipients'] as List)
                Audience(p['family'], p['version'], p['id'], p['name']),
            };
      if (people == null || !stillHere()) return;
      if (!allowed(people, options.keys.toSet(), fixed)) {
        throw StateError('scope');
      }
      final target = people.first;
      final home = options[target]!;
      final request = LifeCheck(
        author: id,
        family: target.family,
        rosterVersion: target.version,
        record: key,
        shareGeneration: generation,
        version: row['version'] ?? 0,
        readers: [for (final p in people) LifeReader(publicId: p.id)],
      );
      await repo.authenticated((api, t) {
        if (!stillHere()) throw StateError('session');
        return api.checkLife(request, t);
      });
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
        if (options[target] != home) throw StateError('changed');
      }

      String? sharingPermit() => serverRecordsEnabled || restart
          ? null
          : updates.permit(target.family);
      final permit = sharingPermit();
      if (!mounted || !stillHere()) return;
      final ok = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) {
          syncDialog = ModalRoute.of<bool>(context);
          return _SharePreview(
            home: home,
            people: [
              for (final person in people)
                options.keys.firstWhere((a) => a == person),
            ],
            preview: sharedText(row),
            date: recordDay(row),
            kind: row['date'] == true ? '约会' : row['kind'] as String? ?? '日记',
            automatedRetry: permit != null,
          );
        },
      );
      syncDialog = null;
      if (!stillHere() || ok != true) return;
      if (permit != sharingPermit()) return;
      await check();
      if (!stillHere() ||
          await repo.diaryOwner() != id ||
          !stillHere() ||
          permit != sharingPermit()) {
        return;
      }
      final selection = firstShare ? [for (final a in people) a.json] : null;
      await markTextPending(
        id,
        row,
        true,
        approval: permit,
        selection: selection,
        restartGeneration: restart ? generation : null,
        active: stillHere,
      );
      if (restart) {
        resetTextShare(row, generation);
        row.remove('textSharingStopped');
      }
      if (selection != null) row['recipients'] = selection;
      row['approval'] = permit;
      row['textPending'] = true;
      if (!stillHere()) return;
      if (permit != null) {
        updates.hasWork = true;
        updates.runAfterManual = true;
        return;
      }
      if (!stillHere() || await repo.diaryOwner() != id || !stillHere()) {
        throw StateError('changed');
      }
      await pendingLife(id, begin: key);
      final latest = (await diaryRows(id)).singleWhere((r) => r['id'] == key);
      if (!stillHere() ||
          latest['trashedAt'] != null ||
          latest['version'] != row['version'] ||
          (latest['shareGeneration'] ?? 0) != generation ||
          latest['textSharingStopped'] == true ||
          latest['body'] != row['body'] ||
          latest['recipients'].toString() != row['recipients'].toString()) {
        throw StateError('changed');
      }
      await repo.authenticated((api, t) async {
        if (!stillHere()) throw StateError('session');
        return sendCheckedLife(api, t, request, sharedText(row), stillHere);
      });
      if (!stillHere()) return;
      applyShareState(key, generation, stopped: false);
      await markTextPending(id, row, false);
      row.remove('textPending');
      row.remove('approval');
      row['textSharedVersion'] = row['version'] ?? 0;
      syncStatus.remove(key);
    } catch (error) {
      if (stillHere()) {
        if (error is ApiFailure && error.code == 'sharing_stopped') {
          syncStatus[key] = '分享状态已变化，请重新核对。';
          unawaited(refreshFamilyTimeline());
        } else {
          syncStatus[key] = syncFailure(error, '未能确认分享结果，请重试核对。');
        }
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

  Future<void> _chooseMedia() async {
    final account = owner;
    final revision = _mediaRevision;
    if (busy || account == null || _media.length >= journalMediaLimit) return;
    bool valid() =>
        active &&
        owner == account &&
        revision == _mediaRevision &&
        view == DiaryView.write &&
        kind == '时光日记' &&
        editing == null;
    setState(() {
      busy = true;
      status = '';
    });
    var picked = <JournalMedia>[];
    var adopted = false;
    try {
      picked = await pickJournalMedia(limit: journalMediaLimit - _media.length);
      if (picked.isEmpty || !valid()) return;
      final batch = <_DraftMedia>[];
      for (final item in picked) {
        if (!valid()) return;
        setState(
          () => _mediaProgress = '正在添加 ${batch.length + 1}/${picked.length}',
        );
        switch (item) {
          case PickedPhoto(:final bytes):
            batch.add(
              _DraftMedia.photo(
                await readPhoto(XFile.fromData(bytes), journal: true),
              ),
            );
          case StagedClip():
            Uint8List? cover;
            try {
              await item.preview((url) async {
                cover = await videoCover(url);
              }, valid);
            } catch (_) {
              // Failure to make a thumbnail needn't prevent playback.
            }
            batch.add(_DraftMedia.video(item, cover));
        }
      }
      if (!valid() ||
          await ref.read(identityProvider).diaryOwner() != account ||
          !valid()) {
        return;
      }
      setState(() => _media.addAll(batch));
      adopted = true;
    } on FormatException catch (error) {
      if (valid()) setState(() => status = error.message);
    } catch (error) {
      if (valid()) {
        setState(
          () => status = switch (error) {
            PlatformException(code: 'size') => '请选择不超过 50 MiB 的视频',
            PlatformException(code: 'photoSize') => '请选择不超过 4 MB 的照片',
            PlatformException(code: 'format') => '请选择可播放的 MP4 或 MOV 视频',
            _ => '本次添加失败，请检查照片和视频后重选。',
          },
        );
      }
    } finally {
      if (!adopted) {
        await Future.wait(
          picked.whereType<StagedClip>().map((clip) => clip.close()),
        );
      }
      if (valid()) {
        setState(() {
          _mediaProgress = null;
          busy = false;
        });
      }
    }
  }

  Future<void> _previewVideo(StagedClip clip) async {
    final account = owner;
    if (busy || account == null) return;
    bool valid() =>
        active && owner == account && _media.any((m) => m.clip == clip);
    setState(() => busy = true);
    try {
      await clip.preview(
        (url) => videoViewer(
          context,
          url,
          valid,
          false,
          () async =>
              valid() &&
              await ref.read(identityProvider).diaryOwner() == account,
        ),
        valid,
      );
    } catch (_) {
      if (valid()) setState(() => status = '无法播放，请重新选择 MP4 或 MOV 格式的视频。');
    } finally {
      if (valid()) setState(() => busy = false);
    }
  }

  Widget _addMediaTile() {
    final empty = _media.isEmpty;
    return OutlinedButton(
      key: const ValueKey('add-media'),
      style: OutlinedButton.styleFrom(
        foregroundColor: Leaf.green,
        backgroundColor: Leaf.mint,
        side: const BorderSide(color: Leaf.line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: EdgeInsets.symmetric(vertical: empty ? 18 : 0, horizontal: 4),
      ),
      onPressed: busy ? null : _chooseMedia,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.add_rounded,
            size: 30,
            semanticLabel: empty ? null : '继续添加照片或视频',
          ),
          if (empty) ...[
            const SizedBox(height: 4),
            const Text('添加照片或视频'),
            const SizedBox(height: 4),
            const Text('可混选，最多 $journalMediaLimit 项', style: Leaf.caption),
          ],
        ],
      ),
    );
  }

  Widget _draftTile(int index, bool Function() current) {
    final item = _media[index];
    return ClipRRect(
      key: ObjectKey(item),
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (item.clip case final clip?)
            GestureDetector(
              onTap: busy ? null : () => _previewVideo(clip),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black),
                  if (item.cover != null)
                    Image.memory(item.cover!, fit: BoxFit.cover),
                  Center(
                    child: Icon(
                      Icons.play_circle_fill_rounded,
                      semanticLabel: '播放第${index + 1}项视频',
                      color: Colors.white,
                      size: 36,
                      shadows: const [
                        Shadow(color: Colors.black45, blurRadius: 6),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else
            StoryPhoto(
              photo: item.photo!,
              digest: null,
              active: current,
              thumbnail: true,
            ),
          Positioned(
            right: 0,
            top: 0,
            child: IconButton(
              tooltip: '移除第${index + 1}项',
              alignment: Alignment.topRight,
              padding: const EdgeInsets.all(5),
              onPressed: busy
                  ? null
                  : () {
                      setState(() {
                        _media.remove(item);
                        status = '';
                      });
                      unawaited(item.clip?.close());
                    },
              icon: const CircleAvatar(
                radius: 11,
                backgroundColor: Colors.black54,
                child: Icon(Icons.close_rounded, size: 16, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mediaDraft(bool Function() current) {
    if (_media.isEmpty) return _addMediaTile();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '已选 ${_media.length}/$journalMediaLimit 项 · 每项单独保存，共用说明',
          style: Leaf.caption,
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) {
            final size = (box.maxWidth - 16) / 3;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < _media.length; i++)
                  SizedBox.square(
                    dimension: size,
                    child: _draftTile(i, current),
                  ),
                if (_media.length < journalMediaLimit)
                  SizedBox.square(dimension: size, child: _addMediaTile()),
              ],
            );
          },
        ),
      ],
    );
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
        final remote = await preferred(account, row, '视频', here);
        if (!here()) return;
        if (remote != null) {
          await viewRemoteClip(remote, here, view);
        } else {
          await readClip(account, row['id'], here, view);
        }
        if (here()) {
          await recordMediaOpen(account, row, false).catchError((Object _) {});
        }
      }
    } catch (e) {
      if (here() && row != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('原件暂不可用，请检查 NAS、权限、文件与设备编码支持')),
        );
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
    if (serverRecordsEnabled && title.text.trim().runes.length > 60) {
      setState(() => status = '标题最多 60 个字符');
      return;
    }
    final batchSize = _media.length;
    if (body.text.trim().runes.length > 500) {
      setState(() => status = '正文最多 500 个字符');
      return;
    }
    final structured =
        serverRecordsEnabled &&
        recordAcceptsEmptyBody(
          kind,
          appointment: date,
          media: editing?['photo'] != null || editing?['video'] != null,
        );
    if (editing == null &&
        serverRecordsEnabled &&
        kind == '时光日记' &&
        photo == null &&
        _media.isEmpty &&
        clip == null) {
      setState(() => status = '请先选择照片或视频');
      return;
    }
    if (body.text.trim().isEmpty &&
        !structured &&
        !(editing == null &&
            kind == '时光日记' &&
            (photo != null || _media.isNotEmpty || clip != null))) {
      setState(() => status = '写点内容再保存');
      return;
    }
    final now = DateTime.now();
    if (readingNote &&
        (kind != '日记' ||
            date ||
            photo != null ||
            _media.isNotEmpty ||
            clip != null ||
            selected != null ||
            !{'', '自己'}.contains(subject.text.trim()) ||
            body.text.trim().isEmpty)) {
      setState(() => status = '读书笔记请选自己，写下自己的感想');
      return;
    }
    final journal = kind == '时光日记';
    final entry = <String, dynamic>{
      'author': id,
      if (readingNote && kind == '日记' && !date) 'readingNote': true,
      '_clip': ?clip,
      if (serverRecordsEnabled &&
          kind == '日记' &&
          !date &&
          title.text.trim().isNotEmpty)
        'title': title.text.trim(),
      if (selected != null) 'memberKey': selected,
      'subject': subject.text.trim().isEmpty ? '自己' : subject.text.trim(),
      'date': date,
      'body': body.text.trim(),
      'backup': backup,
      if (event != null || journal || date && serverRecordsEnabled)
        'occurredAt': (event ?? now).toIso8601String(),
      if (serverRecordsEnabled && date && detail.text.trim().isNotEmpty)
        'place': detail.text.trim(),
      'time': now.toIso8601String(),
    };
    setState(() {
      busy = true;
      if (batchSize > 0) {
        status = '';
        _mediaProgress = '正在保存 1/$batchSize';
      }
    });
    try {
      if (await ref.read(identityProvider).diaryOwner() != id || !stillHere()) {
        if (stillHere()) lock();
        return;
      }
      final old = editing;
      if (serverRecordsEnabled && kind == '日程' && detail.text.isEmpty) {
        throw const FormatException('请选择日程的开始时间');
      }
      if (old == null || serverRecordsEnabled) {
        if (old == null || kind != '影像') {
          entry.addAll(offlineFields(kind, detail.text, photo));
        }
        if (serverRecordsEnabled && kind == '日程') {
          entry['occurredAt'] = DateTime.parse(entry['starts'] as String)
              .toIso8601String();
        }
        if (old != null && kind == '购物清单') {
          final prior = old['shopping'] as Map;
          entry['shopping'] = {
            for (final key in (entry['shopping'] as Map).keys)
              key: prior[key] == true,
          };
        }
        if (!stillHere()) return;
      }
      final changes = old == null || !serverRecordsEnabled
          ? null
          : <String, dynamic>{
              if (entry.containsKey('occurredAt'))
                'occurredAt': entry['occurredAt'],
              if (date)
                'place': entry['place']
              else if (kind == '日记')
                'title': entry['title'],
              for (final field in [
                'shopping',
                'cents',
                'temperature',
                'starts',
              ])
                if (entry.containsKey(field)) field: entry[field],
            };
      late List<Map<String, dynamic>> next;
      do {
        final item = _media.firstOrNull;
        bool valid() =>
            stillHere() &&
            owner == id &&
            (clipActive?.call() ?? true) &&
            (item == null || _media.firstOrNull == item);
        Future<void> probe(Uri url) => videoViewer(
          context,
          url,
          valid,
          true,
          () async =>
              valid() && await ref.read(identityProvider).diaryOwner() == id,
        );
        // The store consumes the clip fields. Always use a fresh map and
        // remove only committed items so retry can't duplicate a saved row.
        final data = <String, dynamic>{
          ...entry,
          if (item?.photo != null) ...offlineFields(kind, '', item!.photo),
          if (item?.clip != null) ...{
            '_stagedClip': item!.clip,
            '_clip': probe,
          },
        };
        next = await ref.read(diaryAppendProvider)(
          id,
          includeTrash: true,
          append: old == null ? data : null,
          appendActive: old == null ? valid : null,
          changes: changes,
          edit: old == null
              ? null
              : (
                  id: old['id'] as String,
                  version: (old['version'] ?? 0) as int,
                  text: entry['body'] as String,
                  active: () => stillHere() && owner == id,
                ),
        );
        if (!valid()) return;
        if (item != null) {
          setState(() {
            entries = next;
            _media.removeAt(0);
            if (_media.isNotEmpty) {
              event ??= now;
              _mediaProgress =
                  '正在保存 ${batchSize - _media.length + 1}/$batchSize';
            }
          });
          await item.clip?.close();
          if (!stillHere() || owner != id) return;
        }
      } while (_media.isNotEmpty);
      if (stillHere()) {
        setState(() {
          entries = next;
          if (old != null) syncStatus.remove(old['id']);
          if (event != null) day = DateUtils.dateOnly(event!);
          if (widget.embedded) {
            view = DiaryView.history;
            search = '';
            if (serverRecordsEnabled) {
              if (old == null) sharing = MomentSharing.all;
              if (!modern ||
                  category !=
                      (journal
                          ? MomentKind.album
                          : MomentKind.of(old ?? entry))) {
                category = MomentKind.all;
              }
              if (journal && old == null) category = MomentKind.album;
              showArchive = false;
              journalOnly = false;
              expandedStory = null;
            } else {
              category = MomentKind.all;
            }
            day = serverRecordsEnabled
                ? DateUtils.dateOnly(recordDay(entry) ?? now)
                : null;
          }
          if (old == null) {
            journalOnly = journal && !serverRecordsEnabled;
            if (journal) {
              view = DiaryView.history;
              if (!serverRecordsEnabled) day = null;
            }
          }
          _resetComposer();
          status =
              old != null &&
                  next.any((r) => r['id'] == old['id'] && r['draft'] != null)
              ? '记录已更新，改动另存为私密草稿'
              : serverRecordsEnabled
              ? '已保存'
              : '已加密保存在本机';
        });
        if (serverRecordsEnabled && view == DiaryView.history) {
          if (scroll.hasClients) scroll.jumpTo(0);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (stillHere() && view == DiaryView.history && scroll.hasClients) {
              scroll.jumpTo(0);
            }
          });
          unawaited(refreshFamilyTimeline());
          _refreshOverview();
        }
      }
    } on FormatException catch (e) {
      if (stillHere()) setState(() => status = e.message);
    } catch (error) {
      if (clip != null) rethrow;
      if (stillHere()) {
        setState(
          () => status =
              error is ApiFailure && error.code == 'record_changed' ||
                  error is StateError && error.message == 'changed'
              ? '这条记录刚在另一台设备更新，请重新打开后修改'
              : serverRecordsEnabled
              ? _media.isNotEmpty
                    ? '已保存 ${batchSize - _media.length} 项，剩余 ${_media.length} 项可重试。请检查网络和文件格式后再保存。'
                    : '保存失败，请检查网络后重试'
              : '保存失败，请重试',
        );
      }
    } finally {
      if (stillHere()) {
        setState(() {
          _mediaProgress = null;
          busy = false;
        });
      }
    }
  }

  static const _createTypes = {
    '日记': '日记',
    '约会': '约会',
    '时光日记': '照片或视频',
    '待办': '待办',
    '纪念日': '纪念日',
    '健康': '健康',
    '照护': '照护',
    '账目': '账目',
    '购物清单': '购物清单',
    '日程': '日程',
    '未来的信': '未来的信',
  };

  static const _specialTypes = {
    '照护': MomentKind.care,
    '待办': MomentKind.todo,
    '纪念日': MomentKind.anniversary,
    '未来的信': MomentKind.letter,
  };

  MomentKind? get _specialComposer =>
      modern && view == DiaryView.write && editing == null
      ? _specialTypes[kind]
      : null;

  Future<void> _changeRecordType(String? value) async {
    if (value == null || value == (date ? '约会' : kind) || _leaving || busy) {
      return;
    }
    _leaving = true;
    try {
      if (!await _leave() || !mounted || !active || busy) return;
      FocusScope.of(context).unfocus();
      setState(() {
        _resetComposer();
        date = value == '约会';
        kind = date ? '日记' : value;
        _care.clear(keepFilter: true);
      });
      if (_specialComposer == MomentKind.care) unawaited(_care.refresh());
      if (scroll.hasClients) scroll.jumpTo(0);
    } finally {
      _leaving = false;
    }
  }

  Widget _typePicker() => InputDecorator(
    decoration: const InputDecoration(labelText: '记录类型'),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: date ? '约会' : kind,
        isExpanded: true,
        isDense: true,
        items: [
          for (final type in _createTypes.entries)
            if (modern || !_specialTypes.containsKey(type.key))
              DropdownMenuItem(value: type.key, child: Text(type.value)),
        ],
        onChanged: busy || _care.saving ? null : _changeRecordType,
      ),
    ),
  );

  String get _recordType => date ? '约会' : (_createTypes[kind] ?? kind);

  Future<void> _chooseRecordTime({bool schedule = false}) async {
    final stillHere = captureVisit();
    final now = DateTime.now();
    final initial = schedule
        ? DateTime.tryParse(detail.text) ?? now
        : event ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: !schedule && initial.isAfter(now) ? now : initial,
      firstDate: DateTime(1),
      lastDate: schedule ? DateTime(9999, 12, 31) : now,
      helpText: schedule
          ? '日程日期'
          : date
          ? '约会日期'
          : '发生日期',
      confirmText: '确定',
      cancelText: '取消',
    );
    if (picked == null || !mounted || !stillHere()) return;
    final time = await pickRecordTime(
      context,
      TimeOfDay.fromDateTime(initial),
      helpText: schedule
          ? '开始时间'
          : date
          ? '约会时间'
          : '发生时间',
    );
    if (time == null || !stillHere()) return;
    final selected = DateTime(
      picked.year,
      picked.month,
      picked.day,
      time.hour,
      time.minute,
    );
    setState(() {
      if (schedule) {
        detail.text = minuteLabel(selected);
      } else if (selected.isAfter(DateTime.now())) {
        status = '请选择已经发生的时间。未来的安排可以记到日程。';
        return;
      } else {
        event = selected;
      }
      status = '';
    });
  }

  Future<void> _readReceipt() async {
    final id = owner;
    if (id == null || busy || !active) return;
    final repo = ref.read(identityProvider);
    final scope = IdentityRepository.receiptScope.value;
    final previous = detail.text;
    FocusScope.of(context).unfocus();
    final draft = await Navigator.push<ReceiptDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => ReceiptEntry(
          id,
          repo,
        ).forDraft(replaceAmount: previous.trim().isNotEmpty),
      ),
    );
    if (draft == null ||
        !active ||
        await repo.diaryOwner() != id ||
        !active ||
        owner != id ||
        scope != IdentityRepository.receiptScope.value ||
        view != DiaryView.write ||
        editing != null ||
        kind != '账目' ||
        busy ||
        previous != detail.text) {
      return;
    }
    setState(() {
      detail.text = draft.amount;
      if (body.text.trim().isEmpty) body.text = draft.merchant;
    });
  }

  Widget _accountRecordFields(bool Function() stillHere) {
    final creating = editing == null;
    final media = kind == '时光日记';
    final noteLabel = switch (_recordType) {
      '日记' => '正文',
      '约会' => '约会记录（选填）',
      '照片或视频' || '影像' => '说明（选填）',
      '账目' => '用途（选填）',
      '日程' => '日程名称',
      _ => '备注（选填）',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!creating) ...[
          Text(_recordType, style: Leaf.title.copyWith(fontSize: 18)),
          const SizedBox(height: 8),
        ],
        ListTile(
          key: const ValueKey('entryTime'),
          contentPadding: EdgeInsets.zero,
          enabled: !busy,
          leading: const Icon(Icons.event_outlined),
          title: Text(
            kind == '日程'
                ? '开始时间'
                : date
                ? '约会时间'
                : '发生时间',
          ),
          subtitle: Text(
            kind == '日程'
                ? (detail.text.isEmpty ? '选择日期和时间' : detail.text)
                : event == null
                ? '今天 · 现在'
                : minuteLabel(event!),
          ),
          trailing: const Icon(Icons.chevron_right_rounded, color: Leaf.soft),
          onTap: () => _chooseRecordTime(schedule: kind == '日程'),
        ),
        if (date) ...[
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('entryDetail'),
            controller: detail,
            enabled: !busy,
            maxLength: 80,
            decoration: const InputDecoration(labelText: '地点（选填）'),
          ),
        ],
        if (kind == '日记' && !date) ...[
          if (creating && serverRecordsEnabled)
            CheckboxListTile(
              title: const Text('记为读书笔记'),
              subtitle: readingNote
                  ? const Text('只写自己的感想，不粘贴原文。保存后在时光的「我的摘记」中查找。')
                  : null,
              value: readingNote,
              onChanged: busy
                  ? null
                  : (v) => setState(() => readingNote = v == true),
            ),
          if (creating && owner != null)
            Text('本人署名 · $owner', style: Leaf.title),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('entryTitle'),
            enableSuggestions: false,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            controller: title,
            enabled: !busy,
            maxLength: 60,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '标题（选填）',
              hintText: '未命名日记',
            ),
          ),
        ],
        if (creating && media) ...[
          const SizedBox(height: 14),
          _mediaDraft(stillHere),
          if (Platform.isAndroid && _media.isEmpty)
            TextButton(
              onPressed: busy ? null : () => clipAction(),
              child: const Text('选短视频并保存'),
            ),
        ],
        if (!creating && MomentKind.of(editing!) == MomentKind.album)
          AspectRatio(
            aspectRatio: 2.5,
            child: GestureDetector(
              onTap: busy || editing!['video'] == null
                  ? null
                  : () => clipAction(editing!),
              child: _poster(editing!, stillHere),
            ),
          ),
        if (kind != '日程' && prompts.containsKey(kind)) ...[
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('entryDetail'),
            controller: detail,
            enabled: !busy,
            maxLines: kind == '购物清单' ? 4 : 1,
            keyboardType: kind == '健康' || kind == '账目'
                ? const TextInputType.numberWithOptions(decimal: true)
                : null,
            decoration: InputDecoration(
              labelText: switch (kind) {
                '购物清单' => '要买的东西',
                '健康' => '体温（℃）',
                _ => '支出金额（元）',
              },
              helperText: kind == '购物清单' ? prompts[kind] : null,
              suffixIcon: modern && creating && kind == '账目'
                  ? TextButton.icon(
                      onPressed: busy ? null : _readReceipt,
                      icon: const Icon(Icons.receipt_long_outlined, size: 18),
                      label: const Text('票据识别'),
                    )
                  : null,
            ),
          ),
        ],
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('entryBody'),
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          controller: body,
          enabled: !busy,
          minLines: kind == '日记' ? (date ? 3 : 6) : 1,
          maxLines: kind == '日记' || media ? 6 : 3,
          maxLength: 500,
          decoration: InputDecoration(
            labelText: noteLabel,
            alignLabelWithHint: true,
          ),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: busy ? null : save,
          child: Text(_mediaProgress ?? (creating ? '保存' : '保存修改')),
        ),
      ],
    );
  }

  List<String> _recipientNames(Map<String, dynamic> row) {
    final names = [
      for (final person in (row['recipients'] as List? ?? []))
        person['name'] as String,
    ];
    if ((row['shareGeneration'] ?? 0) == shareGeneration(row['id'], row) &&
        names.isNotEmpty) {
      return names;
    }
    return [
      for (final copy in familyTimeline)
        if (!copy.incoming && copy.record == row['id'])
          _sharedDiaryPeer(copy.peer),
    ];
  }

  Future<void> openWorks({bool notes = false}) async {
    final id = owner;
    if (id == null || !active) return;
    final repo = ref.read(identityProvider);
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _ChildWorks(repo, id, entries, notes: notes),
      ),
    );
    if (!active || owner != id) return;
    familyTimelineEpoch++;
    readingFamilyTimeline = false;
    if (notes) {
      setState(() => entries = []);
      await load(reloading: true);
    } else {
      await refreshFamilyTimeline();
    }
  }

  Widget _actionsFor(
    Map<String, dynamic> row,
    bool locked,
    bool media, {
    required BuildContext reader,
  }) {
    final textActive = shareSent(row) && !shareStopped(row);
    final canShare = row['draft'] == null || textActive;
    void manageText() {
      if (workGrants.contains(row['id'])) {
        Navigator.of(reader).pop();
        unawaited(openWorks());
        return;
      }
      if (textActive) {
        unawaited(
          showShareDetails(
            record: row['id'],
            names: _recipientNames(row),
            row: row,
          ),
        );
      } else {
        unawaited(syncEntry(row));
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (serverRecordsEnabled &&
            row['author'] == owner &&
            row['trashedAt'] == null &&
            row['subject'] == '自己' &&
            row['date'] != true &&
            row['memberKey'] == null &&
            row['journalFamily'] == null &&
            row['recipients'] == null &&
            row['viewOnly'] != true &&
            row['draft'] == null &&
            (row['kind'] ?? '日记') == '日记' &&
            editing == null)
          TextButton(
            onPressed: locked
                ? null
                : () => Navigator.push(
                    reader,
                    MaterialPageRoute(
                      builder: (_) => WishesPage(
                        ref.read(identityProvider),
                        story: row['id'] as String,
                      ),
                    ),
                  ),
            child: const Text('关联共同心愿'),
          ),
        if (media && textActive)
          TextButton(
            onPressed: locked ? null : manageText,
            child: const Text('管理旧版文字分享'),
          ),
        if (syncStatus[row['id']] case final String message)
          Text(message, style: Leaf.caption),
        if (syncStatus[row['id']] == shareNeedsDevice)
          TextButton(
            onPressed: locked ? null : openSharingDevice,
            child: const Text('前往验证设备'),
          ),
        Row(
          children: [
            if (media)
              recordAction('管理分享', () => manageMedia(row), locked: locked)
            else
              recordAction(
                '管理分享',
                canShare ? manageText : null,
                locked: locked,
              ),
            recordAction(
              row['draft'] == null ? '修改记录' : '核对草稿',
              () {
                Navigator.of(reader).pop();
                select(row);
              },
              key: ValueKey(row['id']),
              locked: locked,
            ),
            recordAction(
              '删除记录',
              () => remove(row),
              key: ValueKey('remove-${row['id']}'),
              danger: true,
              locked: locked,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _page(context);
    if (widget.embedded) return page;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped || !await _leave() || !mounted) return;
        if (ModalRoute.of(this.context)?.isCurrent == true) {
          Navigator.of(this.context).pop();
        }
      },
      child: page,
    );
  }

  Widget _poster(Map<String, dynamic> row, bool Function() here) =>
      row['video'] != null
      ? _VideoPoster(
          key: ValueKey((owner, row['id'], row['video'])),
          owner: owner!,
          id: row['id'],
          active: here,
        )
      : StoryPhoto(
          key: ValueKey((owner, row['id'], row['photoHash'])),
          photo: row['photo'],
          digest: row['photoHash'],
          active: here,
          thumbnail: true,
        );

  Widget _albumTile(
    Map<String, dynamic> row,
    bool locked,
    bool Function() here,
    VoidCallback open,
  ) => Semantics(
    button: true,
    label:
        '${row['video'] != null ? '视频' : '照片'} ${_timeOf(recordDay(row))} ${row['body']}',
    child: GestureDetector(
      key: ValueKey('album-${row['id']}'),
      behavior: HitTestBehavior.opaque,
      onTap: locked
          ? null
          : row['video'] == null
          ? open
          : () => clipAction(row),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _poster(row, here),
            if (row['video'] != null)
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  key: ValueKey('video-actions-${row['id']}'),
                  tooltip: '视频操作',
                  onPressed: locked ? null : open,
                  icon: const CircleAvatar(
                    radius: 13,
                    backgroundColor: Colors.black54,
                    child: Icon(
                      Icons.more_horiz_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  List<Widget> personTags(Map<String, dynamic> row, bool locked) => [
    Wrap(
      children: [
        for (final tag in journalPeople(row).entries)
          InputChip(
            label: Text('标记 · ${tag.value}'),
            deleteButtonTooltipMessage: '取消标记',
            onDeleted: locked ? null : () => tags(row, tag.key),
          ),
        TextButton(
          onPressed: locked
              ? null
              : () => tagging == row['id'] ? setState(closeTags) : tags(row),
          child: Text(tagging == row['id'] ? '完成标记' : '标记人物'),
        ),
      ],
    ),
    if (tagging == row['id']) ...[
      Text(
        roster.isEmpty
            ? '暂无可标记成员'
            : serverRecordsEnabled
            ? '请标记照片中的所有孩子。标记不会分享照片，取消标记也不会解除原件保护。'
            : '标记只用于整理，原件仍归你，不会自动分享。首次标记后，只能在这个家庭内选择对象。',
      ),
      Wrap(
        children: [
          for (final e in roster.entries)
            FilterChip(
              label: Text(e.value),
              selected: journalPeople(row).containsKey(e.key),
              onSelected: locked ? null : (_) => tags(row, e.key),
            ),
        ],
      ),
    ],
  ];

  Widget _ownRecord(
    Map<String, dynamic> row,
    bool locked,
    bool Function() stillHere,
  ) {
    final kind = MomentKind.of(row);
    final date = recordDay(row);
    final media = kind == MomentKind.album;
    final video = row['video'] != null;
    final recipients = media ? mediaRecipients(row) : const <String>[];
    final stopped = shareStopped(row) && recipients.isEmpty;
    final work = workGrants.contains(row['id']);
    final shared = work || recipients.isNotEmpty || !stopped && shareSent(row);
    final names = shared
        ? (recipients.isNotEmpty ? recipients : _recipientNames(row)).join('、')
        : '';
    final visibility = work
        ? '已设置作品分享，当前权限请到「作品分享」核对'
        : stopped
        ? (media ? '文字分享已停止' : '分享已停止，仅自己可见')
        : shared
        ? '${media && recipients.isEmpty ? "文字" : ""}已分享${names.isEmpty ? "" : "给$names"}'
        : row['textPending'] == true
        ? '待确认分享'
        : '仅自己可见';
    final body = (row['body'] as String?) ?? '';
    final title = kind == MomentKind.diary
        ? diaryTitle(row)
        : body.trim().isNotEmpty
        ? body.trim()
        : media
        ? (video ? '视频' : '照片')
        : kind.label;
    final longNote =
        kind != MomentKind.diary &&
        (title.contains('\n') || title.characters.length > 40);
    final items = row['shopping'] as Map?;
    final value = switch (kind) {
      MomentKind.money when row['cents'] is int => momentAmount(row['cents']),
      MomentKind.health when row['temperature'] is num =>
        '${(row['temperature'] as num).toStringAsFixed(1)} ℃',
      MomentKind.shopping when items != null =>
        '${items.values.where((v) => v == true).length}/${items.length}',
      _ => null,
    };
    return RecordLink(
      key: ValueKey(('moment-card', row['id'])),
      identity: (kind, title, body),
      row: (open) => album
          ? _albumTile(row, locked, stillHere, open)
          : MomentRow(
              tileKey: ValueKey('open-moment-${row['id']}'),
              kind: kind,
              title: title,
              shared: shared,
              meta: _timeOf(date),
              value: value,
              onTap: locked ? null : open,
              leading: media
                  ? Semantics(
                      label: video ? '视频' : '照片',
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox.square(
                          dimension: 36,
                          child: _poster(row, stillHere),
                        ),
                      ),
                    )
                  : null,
            ),
      detail: (reader) => RecordPage(
        kind: kind,
        title: longNote ? kind.label : title,
        date: date == null ? null : minuteLabel(date),
        shared: shared,
        visibility: visibility,
        subject: row['subject'] as String?,
        hasDraft: row['draft'] != null,
        actions: _actionsFor(row, locked, media, reader: reader),
        children: [
          if (serverRecordsEnabled &&
              kind == MomentKind.diary &&
              owner != null &&
              row['author'] == owner)
            Text('本人署名 · $owner', style: Leaf.caption),
          if (kind == MomentKind.diary || longNote)
            Text(body, style: const TextStyle(fontSize: 18, height: 1.8)),
          if (row['place'] case final String place when place.isNotEmpty)
            Text('地点 · $place', style: Leaf.title),
          if (value != null)
            Text(switch (kind) {
              MomentKind.shopping => '已购 $value 项',
              MomentKind.health => '体温 $value',
              _ => '支出 $value',
            }, style: Leaf.title.copyWith(color: kind.tone)),
          if (items != null)
            for (final name in items.keys.cast<String>())
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(name),
                value: items[name],
                onChanged: locked ? null : (_) => purchase(row, name),
              ),
          if (media && video)
            GestureDetector(
              onTap: locked ? null : () => clipAction(row),
              child: AspectRatio(
                aspectRatio: 1.6,
                child: _poster(row, stillHere),
              ),
            )
          else if (media)
            storyImage(row, stillHere),
          if (media && !video && row['kind'] == '时光日记')
            ...personTags(row, locked),
        ],
      ),
    );
  }

  Widget _recordCard(_Moment entry, bool locked, bool Function() stillHere) {
    final account = owner;
    Future<bool> verify() async =>
        stillHere() &&
        await ref.read(identityProvider).diaryOwner() == account &&
        stillHere() &&
        owner == account;
    if (entry.care case final item?) {
      return _care.card(item, locked);
    }
    if (entry.anniversary case final item?) {
      return RecordLink(
        key: ValueKey('timeline-anniversary-${item.id}'),
        row: (open) =>
            anniversaryRow(item, DateTime.now(), locked ? null : open),
        detail: (_) => Anniversaries(
          repo: ref.read(identityProvider),
          owner: account!,
          verify: verify,
          detailId: item.id,
        ),
        onClosed: _refreshDates,
      );
    }
    if (entry.envelope case final envelope?) {
      final id = envelope.info.letter;
      return RecordLink(
        key: ValueKey('timeline-letter-$id'),
        row: (open) => letterRow(
          envelope.number,
          envelope.state,
          entry.date!,
          locked ? null : open,
        ),
        detail: (_) => FutureLetters(
          key: ValueKey(id),
          owner: account!,
          current: stillHere,
          detailId: id,
        ),
        onClosed: _refreshEnvelopes,
      );
    }
    if (entry.task case final item?) {
      return RecordLink(
        key: ValueKey('timeline-task-${item.id}'),
        row: (open) => taskRow(
          item,
          open: locked ? null : open,
          complete: locked ? null : () => _completeTask(item),
          reminder: _remindedTasks.contains(item.id),
        ),
        detail: (_) => Todos(
          repo: ref.read(identityProvider),
          owner: account!,
          verify: verify,
          detailId: item.id,
        ),
        onClosed: _refreshTasks,
      );
    }
    if (entry.shared case final item?) {
      return _IncomingDiaryCard(
        item,
        onManage: item.incoming || busy
            ? null
            : () => showShareDetails(
                record: item.record,
                names: [
                  for (final copy in familyTimeline)
                    if (!copy.incoming && copy.record == item.record)
                      _sharedDiaryPeer(copy.peer),
                ],
              ),
      );
    }
    final row = entry.own!;
    if (modern) return _ownRecord(row, locked, stillHere);
    return Card(
      key: ValueKey(('moment-card', row['id'])),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                recordDay(row)?.toIso8601String().substring(0, 10) ?? '日期未知',
                if (row['date'] == true)
                  '约会'
                else if (serverRecordsEnabled && row['video'] != null)
                  '视频'
                else if (serverRecordsEnabled && row['photo'] != null)
                  '照片'
                else
                  row['kind'] as String? ?? '日记',
                if (!serverRecordsEnabled || row['subject'] != '自己')
                  row['subject'] as String? ?? '自己',
              ].join(' · '),
              style: Leaf.caption.copyWith(
                fontWeight: FontWeight.w600,
                color: Leaf.green,
              ),
            ),
            if (serverRecordsEnabled && row['date'] == true)
              Text(
                [
                  if (recordDay(row) case final time?) minuteLabel(time),
                  if (row['place'] case final String place) place,
                ].join(' · '),
                style: Leaf.caption,
              ),
            if (serverRecordsEnabled && MomentKind.of(row) == MomentKind.diary)
              Text(diaryTitle(row), style: Leaf.title)
            else if ((row['body'] as String).isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                row['body'] as String,
                style: const TextStyle(fontSize: 17, height: 1.7),
              ),
            ],
            const SizedBox(height: 10),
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
              if (!serverRecordsEnabled) ...personTags(row, locked),
            ],
            if (!modern) ...[
              if (row['shopping'] case final Map items)
                for (final item in items.keys)
                  CheckboxListTile(
                    title: Text(item),
                    value: items[item],
                    onChanged: locked ? null : (_) => purchase(row, item),
                  )
              else if (details(row).isNotEmpty)
                Text(details(row)),
            ],
            if (row.containsKey('photo') || row.containsKey('photoHash'))
              storyImage(row, stillHere),
            if (row['video'] != null)
              TextButton(
                onPressed: locked ? null : () => clipAction(row),
                child: serverRecordsEnabled || owner == null
                    ? const Text('播放视频')
                    : FutureBuilder(
                        future: originalFor(owner!, row, '视频'),
                        builder: (_, snapshot) => Text(
                          snapshot.connectionState != ConnectionState.done ||
                                  snapshot.hasError
                              ? '播放视频'
                              : snapshot.hasData
                              ? '播放 NAS 视频'
                              : '播放本机视频',
                        ),
                      ),
              ),
            if (!modern &&
                !shareStopped(row) &&
                !shareSent(row) &&
                (row['recipients'] as List?)?.isNotEmpty != true)
              const Text('仅自己', style: Leaf.caption),
            if (row['video'] != null && row['author'] == owner)
              TextButton(
                onPressed: locked ? null : () => photos(row, video: true),
                child: const Text('分享这段视频'),
              ),
            if (!serverRecordsEnabled && eligiblePhoto(row, owner!, null)) ...[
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
                      locked || activePhotos().length != selectedPhotos.length
                      ? null
                      : () => photos(row, history: true),
                  child: Text('主动分享旧记录（${selectedPhotos.length} 张）'),
                ),
            ],
            if (row['photo'] is String && row['author'] == owner)
              TextButton(
                onPressed: busy ? null : () => photos(row),
                child: const Text('分享这张照片'),
              ),
            if (!serverRecordsEnabled &&
                row['photo'] is String &&
                row['author'] == owner &&
                row['kind'] == '时光日记' &&
                row['trashedAt'] == null)
              TextButton(
                onPressed: locked ? null : () => photos(row, couple: true),
                child: const Text('分享为伴侣合影'),
              ),
            if (!serverRecordsEnabled && photoOnly(row))
              Text(row['video'] != null ? '视频仅保存在本机' : '照片默认仅本机，添加正文后可单独发送文字'),
            if (row['author'] == owner &&
                editing == null &&
                (shareStopped(row) ||
                    shareSent(row) ||
                    !photoOnly(row) && row['draft'] == null)) ...[
              if (shareStopped(row)) const Text('分享已停止', style: Leaf.caption),
              if (shareSent(row) ||
                  !photoOnly(row) && row['draft'] == null) ...[
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : shareSent(row)
                      ? () => showShareDetails(
                          record: row['id'] as String,
                          names: [
                            for (final person
                                in (row['recipients'] as List? ?? []))
                              person['name'] as String,
                          ],
                          row: row,
                        )
                      : () => syncEntry(row),
                  icon: const Icon(Icons.ios_share_rounded, size: 17),
                  label: Text(
                    shareSent(row)
                        ? '管理分享'
                        : !shareStopped(row) && row['textPending'] == true
                        ? '继续分享'
                        : '分享给家人',
                  ),
                ),
                if (row['textPending'] == true &&
                    !shareStopped(row) &&
                    !shareSent(row))
                  Text(
                    row['approval'] != null &&
                            row['approval'] == updates.approval
                        ? '已确认 · 等待发送'
                        : '待确认发送',
                    style: Leaf.caption,
                  ),
                if (!modern && shareSent(row) && row['recipients'] is List)
                  Text(
                    '已分享给${(row['recipients'] as List).map((person) => person['name']).join('、')}',
                    style: Leaf.caption,
                  ),
              ],
              if (syncStatus.containsKey(row['id']))
                Text(syncStatus[row['id']]!, style: Leaf.caption),
              if (syncStatus[row['id']] == shareNeedsDevice)
                TextButton(
                  onPressed: busy ? null : openSharingDevice,
                  child: const Text('前往验证设备'),
                ),
            ],
            _recordActions(row, [
              if (row['occurredAt'] != null && recordDay(row) != null)
                Text(
                  "发生于 ${minuteLabel(recordDay(row)!)} · 创建于 ${row['time'].toString().replaceFirst('T', ' ').split('.').first}",
                ),
              if (marks != null &&
                  row['author'] == owner &&
                  [null, '日记', '时光日记', '影像'].contains(row['kind']))
                TextButton(
                  onPressed: locked ? null : () => archiveAction(row),
                  child: Text(showArchive ? '移出往事归档' : '收入往事归档'),
                ),
              if (!serverRecordsEnabled)
                Text(
                  "本人记录 · ${row['backup'] == true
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
                      style: TextButton.styleFrom(foregroundColor: Leaf.clay),
                      onPressed: busy ? null : () => remove(row),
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
                                    title: const Text('放弃未保存的新记录？'),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(c, false),
                                        child: const Text('继续填写'),
                                      ),
                                      TextButton(
                                        onPressed: () => Navigator.pop(c, true),
                                        child: const Text('放弃'),
                                      ),
                                    ],
                                  ),
                                );
                                if (ok != true || !stillHere() || busy) {
                                  return;
                                }
                              }
                              select(row);
                            },
                      child: Text(row['draft'] == null ? '修改记录' : '核对私密草稿'),
                    ),
                  ],
                ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _recordActions(Map<String, dynamic> row, List<Widget> actions) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      key: ValueKey(('record', row['id'])),
      title: Text(
        row['draft'] != null ? '有私密草稿待核对' : '记录详情与编辑',
        style: Leaf.caption,
      ),
      initiallyExpanded: row['draft'] != null,
      children: actions,
    );
  }

  Widget _page(BuildContext context) {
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
    final scope = modern ? sharing : MomentSharing.all;
    final unrestricted = scope == MomentSharing.all;
    final sentOnly = scope == MomentSharing.sent;
    final filterText = search.toLowerCase();
    final localIds = entries.map((row) => row['id']).toSet();
    final sentMediaIds = {
      if (sentOnly)
        for (final item in familyMedia)
          if (item.outgoing && item.record.isNotEmpty) item.record,
    };
    final labels = <String, String>{
      if (modern && album)
        for (final r in active)
          if (r['photo'] != null) ...journalPeople(r),
    };
    final selectedPerson = labels.containsKey(albumPerson) ? albumPerson : null;
    final visible = onDay(month == null ? active : inMonth(active, month), day)
        .where(
          (row) =>
              (unrestricted ||
                  sentOnly &&
                      row['author'] == owner &&
                      (workGrants.contains(row['id']) ||
                          shareSent(row) ||
                          sentMediaIds.contains(row['id']))) &&
              (selectedPerson == null ||
                  journalPeople(row).containsKey(selectedPerson)) &&
              matchesMoment(row, category, search),
        )
        .toList();
    // A linked grant is represented by its original record, even with multiple
    // recipients. Independent uploads have no record date and use All dates.
    final sharedMedia =
        selectedPerson == null &&
            modern &&
            (album || category == MomentKind.all)
        ? familyMedia
              .where(
                (i) =>
                    (sentOnly
                        ? i.outgoing && !localIds.contains(i.record)
                        : !i.outgoing) &&
                    (day == null || DateUtils.isSameDay(day, i.time)) &&
                    (filterText.isEmpty ||
                        i.name.toLowerCase().contains(filterText) ||
                        (i.video ? '视频' : '照片').contains(filterText)),
              )
              .toList()
        : const <_FamilyMedia>[];
    final received = showArchive || journalOnly || album
        ? const <LifeItem>[]
        : familyTimeline.where((item) {
            final time = sharedMomentDay(item.content);
            return (unrestricted ||
                    item.incoming == (scope == MomentSharing.received)) &&
                (category == MomentKind.all ||
                    _sharedKind(item.content) == category) &&
                (item.incoming || !localIds.contains(item.record)) &&
                (day == null || DateUtils.isSameDay(day, time)) &&
                (search.isEmpty ||
                    ((_sharedKind(item.content) ?? MomentKind.diary) ==
                                MomentKind.diary
                            ? sharedDiaryTitle(item.content) ?? '未命名日记'
                            : item.content)
                        .toLowerCase()
                        .contains(filterText) ||
                    _sharedDiaryPeer(item.peer)
                        .toLowerCase()
                        .contains(filterText));
          }).toList();
    final nowMs = ref.read(letterClock)().millisecondsSinceEpoch;
    final overview =
        modern &&
        unrestricted &&
        category == MomentKind.all &&
        view == DiaryView.history;
    final careOnly = modern && category == MomentKind.care;
    final timeline = <_Moment>[
      if (overview || (careOnly && view == DiaryView.history))
        for (final item in _care.entries(day, filterText, careOnly))
          (
            date: item.date,
            care: item,
            own: null,
            shared: null,
            task: null,
            anniversary: null,
            envelope: null,
          ),
      for (final row in visible)
        (
          date: recordDay(row),
          own: row,
          shared: null,
          task: null,
          anniversary: null,
          care: null,
          envelope: null,
        ),
      for (final item in received)
        (
          date: sharedMomentDay(item.content),
          own: null,
          shared: item,
          task: null,
          anniversary: null,
          care: null,
          envelope: null,
        ),
      if (overview)
        for (final (index, info) in _envelopes.indexed)
          if (DateTime.tryParse(info.day) case final date?)
            if ((info.state == 'sealed' && info.opensMs <= nowMs
                    ? '已到期'
                    : _letterState(info.state))
                case final state
                when _envelopeMatches(day, filterText, index + 1, date, state))
              (
                date: date,
                own: null,
                shared: null,
                task: null,
                anniversary: null,
                care: null,
                envelope: (number: index + 1, info: info, state: state),
              ),
      if (overview)
        for (final date in _specialDays)
          if (date.matches(day, filterText))
            (
              date: date.occurrence(day ?? DateTime.now()),
              own: null,
              shared: null,
              task: null,
              anniversary: date,
              care: null,
              envelope: null,
            ),
      if (overview ||
          sentOnly &&
              (category == MomentKind.all || category == MomentKind.todo))
        for (final task in _tasks)
          if (task.deletedMs == 0 &&
              (!sentOnly || task.state == 'sent') &&
              (filterText.isEmpty ||
                  '待办 ${task.title}'.toLowerCase().contains(filterText)))
            if (taskDay(task, DateTime.now()) case final time
                when day == null || DateUtils.isSameDay(day, time))
              // Checking an undated task shouldn't move the card away from the tap.
              (
                date: task.due == 0 ? DateUtils.dateOnly(time) : time,
                own: null,
                shared: null,
                task: task,
                anniversary: null,
                care: null,
                envelope: null,
              ),
    ];
    if (received.isNotEmpty || modern) {
      timeline.sort(
        (a, b) => (b.date?.millisecondsSinceEpoch ?? 0).compareTo(
          a.date?.millisecondsSinceEpoch ?? 0,
        ),
      );
    }
    final historyPage = view == DiaryView.history;
    final tasks = view == DiaryView.todos;
    final inlineTasks =
        modern && unrestricted && historyPage && category == MomentKind.todo;
    final inlineLetters =
        modern && unrestricted && historyPage && category == MomentKind.letter;
    final inlineDates =
        modern &&
        unrestricted &&
        historyPage &&
        category == MomentKind.anniversary;
    final regularHistory =
        historyPage && !inlineTasks && !inlineLetters && !inlineDates;
    final composing = view == DiaryView.write;
    final special = _specialComposer;
    final letters = inlineLetters || special == MomentKind.letter;
    final taskRecords = inlineTasks || special == MomentKind.todo;
    final dates = inlineDates || special == MomentKind.anniversary;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        leading:
            serverRecordsEnabled &&
                widget.embedded &&
                (composing || tasks || view == DiaryView.anniversaries)
            ? IconButton(
                tooltip: '返回',
                onPressed: busy ? null : _back,
                icon: const Icon(Icons.arrow_back_ios_new_rounded),
              )
            : null,
        centerTitle: false,
        titleSpacing:
            widget.embedded &&
                (composing || tasks || view == DiaryView.anniversaries) &&
                serverRecordsEnabled
            ? 0
            : widget.embedded
            ? 20
            : null,
        title: Text(switch (view) {
          DiaryView.write =>
            serverRecordsEnabled
                ? editing == null
                      ? '新建记录'
                      : '编辑记录'
                : '私人日记',
          DiaryView.history => '时光',
          DiaryView.todos => '待办',
          DiaryView.anniversaries => '纪念日历',
        }, style: Leaf.title.copyWith(fontSize: widget.embedded ? 28 : 19)),
        actions: owner == null
            ? null
            : [
                if (tasks || inlineTasks)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            if (!await _leave() || !mounted) return;
                            if (context.mounted) context.push('/care');
                          },
                    child: const Text('准备交班'),
                  ),
                if (tasks) ...[
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            if (!await _leave() || !mounted) return;
                            _show(DiaryView.anniversaries);
                          },
                    child: const Text('纪念日'),
                  ),
                  if (!serverRecordsEnabled || widget.guard == null)
                    IconButton(
                      tooltip: '新建待办',
                      onPressed: () => todoKey.currentState?.createTask(),
                      icon: const Icon(Icons.add_circle_outline_rounded),
                    ),
                ] else if (view == DiaryView.anniversaries &&
                    !serverRecordsEnabled)
                  TextButton(
                    onPressed: busy ? null : () => _show(DiaryView.todos),
                    child: const Text('返回待办'),
                  )
                else ...[
                  if (serverRecordsEnabled && historyPage && owner != null)
                    IconButton(
                      tooltip: '人生第一次',
                      icon: const Icon(Icons.star_outline),
                      onPressed: locked || busy
                          ? null
                          : () {
                              final repo = ref.read(identityProvider);
                              final id = owner!;
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => FirstMoments(repo, id),
                                ),
                              );
                            },
                    ),
                  if (modern &&
                      historyPage &&
                      (!unrestricted ||
                          category != MomentKind.all ||
                          !DateUtils.isSameDay(day, DateTime.now()) ||
                          search.isNotEmpty))
                    TextButton(
                      key: const ValueKey('reset-filters'),
                      onPressed: locked
                          ? null
                          : () => _open(MomentKind.all, false),
                      child: const Text('重置'),
                    ),
                  if (historyPage)
                    IconButton(
                      tooltip: '搜索时光',
                      onPressed: locked ? null : _search,
                      icon: const Icon(Icons.search_rounded),
                    ),
                  if (historyPage &&
                      (!serverRecordsEnabled || widget.guard == null))
                    IconButton(
                      tooltip: serverRecordsEnabled ? '新建记录' : '写日记',
                      onPressed: busy
                          ? null
                          : () async {
                              if (!modern) {
                                _show(DiaryView.write);
                                return;
                              }
                              final target = await showMomentMenu(context);
                              if (this.active && target != null) {
                                await _open(target, true);
                              }
                            },
                      icon: serverRecordsEnabled
                          ? const CircleAvatar(
                              radius: 18,
                              backgroundColor: Leaf.green,
                              child: Icon(
                                Icons.add_rounded,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.edit_outlined),
                    ),
                  if (composing && !serverRecordsEnabled)
                    TextButton(
                      onPressed: busy ? null : () => _show(DiaryView.history),
                      child: const Text('时光'),
                    ),
                  if (!serverRecordsEnabled || regularHistory)
                    PopupMenuButton<String>(
                      tooltip: '更多时光选项',
                      enabled: !busy || readingBoard,
                      onSelected: (action) {
                        switch (action) {
                          case 'couple':
                            photos(null, couple: true);
                          case 'photo':
                            photos(null);
                          case 'video':
                            photos(null, video: true);
                          case 'updates':
                            setState(() => syncOptions = !syncOptions);
                            if (scroll.hasClients) scroll.jumpTo(0);
                          case 'legacy':
                            final id = owner;
                            if (id != null) {
                              final page = LegacyPage(
                                ref.read(identityProvider),
                                id,
                              );
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(builder: (_) => page),
                              );
                            }
                          case 'life':
                            showLife();
                          case 'notes':
                            unawaited(openWorks(notes: true));
                          case 'memory':
                            final id = owner;
                            if (id != null) {
                              final page = MemorySearch(
                                ref.read(identityProvider),
                                id,
                                ref.read(chatClientFactory),
                              );
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(builder: (_) => page),
                              );
                            }
                          case 'focus':
                            final id = owner;
                            if (id != null) {
                              final repo = ref.read(identityProvider);
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => _FocusReview(repo, id),
                                ),
                              );
                            }
                          case 'works':
                            unawaited(openWorks());
                          case 'artwork':
                            final account = owner;
                            if (account != null) {
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => ArtworkPage(
                                    ref.read(identityProvider),
                                    account,
                                  ),
                                ),
                              );
                            }
                          case 'journal':
                            selectHistoryMode();
                            setState(() => journalOnly = true);
                          case 'archive':
                            selectHistoryMode(archive: true);
                          case 'refresh':
                            _care.refreshIfVisible();
                            unawaited(refreshFamilyTimeline());
                          case 'letters':
                            showFutureLetters();
                          case 'grants':
                            showGrants();
                        }
                      },
                      itemBuilder: (_) => [
                        if (historyPage) ...[
                          if (serverRecordsEnabled && owner != null)
                            const PopupMenuItem(
                              value: 'memory',
                              child: Text('AI 检索往事'),
                            ),
                          if (serverRecordsEnabled)
                            const PopupMenuItem(
                              value: 'notes',
                              child: Text('我的摘记'),
                            ),
                          if (serverRecordsEnabled && owner != null)
                            const PopupMenuItem(
                              value: 'focus',
                              child: Text('专注与学习回顾'),
                            ),
                          if (serverRecordsEnabled)
                            const PopupMenuItem(
                              value: 'works',
                              child: Text('作品分享'),
                            ),
                          if (!serverRecordsEnabled && marks != null)
                            const PopupMenuItem(
                              value: 'archive',
                              child: Text('往事归档'),
                            ),
                          if (serverRecordsEnabled && owner != null)
                            const PopupMenuItem(
                              value: 'artwork',
                              child: Text('作品集'),
                            ),
                          if (!serverRecordsEnabled)
                            const PopupMenuItem(
                              value: 'journal',
                              child: Text(
                                serverRecordsEnabled ? '时光日记与导出' : '时光日记',
                              ),
                            ),
                          if (!serverRecordsEnabled)
                            const PopupMenuItem(
                              value: 'letters',
                              child: Text('未来的信'),
                            ),
                          if (!serverRecordsEnabled) ...[
                            const PopupMenuItem(
                              value: 'refresh',
                              child: Text('刷新时光'),
                            ),
                            const PopupMenuItem(
                              value: 'couple',
                              child: Text('两个人的合影'),
                            ),
                            const PopupMenuItem(
                              value: 'photo',
                              child: Text('同步照片'),
                            ),
                            const PopupMenuItem(
                              value: 'video',
                              child: Text('同步视频'),
                            ),
                          ],
                        ],
                        if (!serverRecordsEnabled)
                          PopupMenuItem(
                            value: 'updates',
                            child: Text(syncOptions ? '收起自动更新设置' : '前台自动更新设置'),
                          ),
                        if (serverRecordsEnabled && owner != null)
                          const PopupMenuItem(
                            value: 'legacy',
                            child: Text('时光传承'),
                          ),
                        const PopupMenuItem(
                          value: 'life',
                          child: Text('分享接收设置'),
                        ),
                        if (!serverRecordsEnabled)
                          const PopupMenuItem(
                            value: 'grants',
                            child: Text('联网核对成员授权'),
                          ),
                      ],
                    ),
                ],
              ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (owner != null && modern && historyPage)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 8),
                child: MomentPicker(
                  childFilter: careOnly ? _care.filter(locked) : null,
                  selected: category,
                  sharing: scope,
                  onSharing: locked
                      ? null
                      : (value) => _open(
                          category,
                          false,
                          reset: false,
                          nextSharing: value,
                        ),
                  day: day,
                  onSelect: locked
                      ? null
                      : (kind) => _open(kind, false, reset: false),
                  onDay: locked ? null : _filterDay,
                ),
              ),
            Expanded(
              child: ListView(
                key: ValueKey(view),
                scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                children: [
                  if (historyPage && careOnly && owner != null)
                    ..._care.indicators(),
                  if (historyPage &&
                      modern &&
                      album &&
                      serverRecordsEnabled &&
                      unrestricted &&
                      !locked &&
                      owner != null)
                    ArtworkLink(
                      ref.read(identityProvider),
                      owner!,
                      fromAlbum: true,
                    ),
                  if (historyPage &&
                      modern &&
                      album &&
                      serverRecordsEnabled &&
                      owner != null)
                    for (final tool in [
                      "yearbook",
                      "clip",
                      "mask",
                      "cards",
                      "copies",
                    ])
                      TextButton.icon(
                        icon: Icon(
                          tool == "clip"
                              ? Icons.movie
                              : tool == "mask"
                              ? Icons.shield_outlined
                              : tool == "cards"
                              ? Icons.cake
                              : Icons.crop,
                        ),
                        label: Text(
                          tool == "yearbook"
                              ? "成长年册"
                              : tool == "clip"
                              ? "短片与动图"
                              : tool == "mask"
                              ? '照片与视频遮挡'
                              : tool == "cards"
                              ? '成长卡片与拼图'
                              : '原片与编辑副本',
                        ),
                        onPressed: locked
                            ? null
                            : () async {
                                final account = owner!;
                                try {
                                  final homes = await _homes();
                                  if (!this.active ||
                                      !context.mounted ||
                                      owner != account) {
                                    return;
                                  }
                                  if (homes.isEmpty) throw StateError('family');
                                  final home = homes.length == 1
                                      ? homes.single
                                      : await showDialog<LocalFamily>(
                                          context: context,
                                          builder: (ctx) => SimpleDialog(
                                            title: const Text('选择小家'),
                                            children: [
                                              for (final h in homes)
                                                SimpleDialogOption(
                                                  onPressed: () =>
                                                      Navigator.pop(ctx, h),
                                                  child: Text(h.name),
                                                ),
                                            ],
                                          ),
                                        );
                                  if (home == null ||
                                      !this.active ||
                                      !context.mounted ||
                                      owner != account) {
                                    return;
                                  }
                                  final repo = ref.read(identityProvider);
                                  await Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => tool == "clip"
                                          ? ShortClips(
                                              owner: account,
                                              home: home,
                                              repo: repo,
                                              rows: entries,
                                            )
                                          : tool == "mask"
                                          ? MediaRedaction(
                                              owner: account,
                                              home: home,
                                              repo: repo,
                                              rows: entries,
                                            )
                                          : PhotoCopies(
                                              cards: tool == "cards",
                                              yearbook: tool == "yearbook",
                                              owner: account,
                                              home: home,
                                              repo: repo,
                                              rows: entries,
                                            ),
                                    ),
                                  );
                                } catch (_) {
                                  if (this.active) {
                                    setState(() => status = '暂时无法核对小家，请重试。');
                                  }
                                }
                              },
                      ),
                  if (historyPage &&
                      modern &&
                      album &&
                      serverRecordsEnabled &&
                      owner != null)
                    TextButton.icon(
                      icon: const Icon(Icons.movie_outlined),
                      label: const Text('制作成长 MV'),
                      onPressed: locked
                          ? null
                          : () async {
                              final account = owner!;
                              try {
                                final homes = await _homes();
                                if (!this.active ||
                                    !context.mounted ||
                                    owner != account) {
                                  return;
                                }
                                if (homes.isEmpty) throw StateError('family');
                                final home = homes.length == 1
                                    ? homes.single
                                    : await showDialog<LocalFamily>(
                                        context: context,
                                        builder: (ctx) => SimpleDialog(
                                          title: const Text('选择小家'),
                                          children: [
                                            for (final h in homes)
                                              SimpleDialogOption(
                                                onPressed: () =>
                                                    Navigator.pop(ctx, h),
                                                child: Text(h.name),
                                              ),
                                          ],
                                        ),
                                      );
                                if (home == null ||
                                    !this.active ||
                                    !context.mounted ||
                                    owner != account) {
                                  return;
                                }
                                final repo = ref.read(identityProvider);
                                await Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => GrowthMovie(
                                      owner: account,
                                      home: home,
                                      repo: repo,
                                      rows: entries,
                                    ),
                                  ),
                                );
                              } catch (_) {
                                if (this.active) {
                                  setState(() => status = '暂时无法核对小家，请重试。');
                                }
                              }
                            },
                    ),
                  if (historyPage &&
                      modern &&
                      album &&
                      serverRecordsEnabled &&
                      owner != null)
                    TextButton.icon(
                      icon: const Icon(Icons.history),
                      label: const Text('回看往年今天'),
                      onPressed: locked
                          ? null
                          : () {
                              final account = owner!;
                              final repo = ref.read(identityProvider);
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => _Recall(account, repo),
                                ),
                              );
                            },
                    ),
                  if (historyPage && modern && album)
                    Wrap(
                      spacing: 8,
                      children: [
                        if (labels.isNotEmpty)
                          ChoiceChip(
                            label: const Text('全部人物'),
                            selected: selectedPerson == null,
                            onSelected: locked
                                ? null
                                : (_) => setState(() => albumPerson = null),
                          ),
                        for (final e in labels.entries)
                          ChoiceChip(
                            key: ValueKey('person-${e.key}'),
                            label: Text(e.value),
                            selected: selectedPerson == e.key,
                            onSelected: locked
                                ? null
                                : (v) => setState(
                                    () => albumPerson = v ? e.key : null,
                                  ),
                          ),
                      ],
                    ),
                  if (!serverRecordsEnabled &&
                      widget.trash &&
                      owner != null &&
                      !entries.any((r) => r['trashedAt'] != null))
                    const Text('本机回收站为空'),
                  if (!serverRecordsEnabled &&
                      historyPage &&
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
                      if (reception == shareNeedsDevice)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            onPressed: busy ? null : openSharingDevice,
                            child: const Text('前往验证设备'),
                          ),
                        ),
                      if (syncOptions)
                        Surface(
                          child: Column(
                            children: [
                              ...updates.controls(this),
                              TextButton(
                                onPressed: () =>
                                    setState(() => syncOptions = false),
                                child: const Text('收起设置'),
                              ),
                            ],
                          ),
                        )
                      else if (!serverRecordsEnabled &&
                          updates.message.isNotEmpty)
                        Text(updates.message, style: Leaf.caption),
                      if (pendingStop)
                        const Text('停止共享待同步，对方可能仍可查看。联网后点下方按钮重试。'),
                      if (historyPage) ...[
                        if (modern) ...[
                          if (search.isNotEmpty)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: InputChip(
                                label: Text(
                                  search,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onDeleted: () => setState(() => search = ''),
                              ),
                            ),
                          if (sentOnly)
                            for (final item in sharedMedia)
                              MomentRow(
                                tileKey: ValueKey('sent-media-${item.asset}'),
                                kind: MomentKind.album,
                                title:
                                    '${item.video ? "视频" : "照片"} · ${item.name}',
                                meta: item.record.isEmpty
                                    ? '旧版分享'
                                    : item.time == null
                                    ? item.home
                                    : minuteLabel(item.time!),
                                shared: true,
                                leading: SizedBox.square(
                                  dimension: 40,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(9),
                                    child: _MediaThumbnail(
                                      key: ValueKey(item),
                                      item: item,
                                      owner: owner!,
                                      repo: ref.read(identityProvider),
                                      active: () =>
                                          stillHere() &&
                                          updates.unlocked() &&
                                          familyMedia.contains(item),
                                    ),
                                  ),
                                ),
                                onTap: locked
                                    ? null
                                    : () => manageMedia(null, detached: item),
                              )
                          else if (sharedMedia.isNotEmpty) ...[
                            Text(
                              '家人分享 · ${sharedMedia.length}',
                              style: Leaf.title.copyWith(fontSize: 16),
                            ),
                            SizedBox(
                              height:
                                  100 +
                                  MediaQuery.textScalerOf(context).scale(16),
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: sharedMedia.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(width: 6),
                                itemBuilder: (context, index) {
                                  final item = sharedMedia[index];
                                  return SizedBox(
                                    width: 100,
                                    child: _GrantedPreview(
                                      key: ValueKey((owner, item)),
                                      item: item,
                                      owner: owner!,
                                      repo: ref.read(identityProvider),
                                      active: () =>
                                          stillHere() &&
                                          updates.unlocked() &&
                                          familyMedia.contains(item),
                                      enabled: !locked,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ] else ...[
                          if (showArchive)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.archive_outlined,
                                color: Leaf.green,
                              ),
                              title: const Text('往事归档', style: Leaf.title),
                              trailing: TextButton(
                                onPressed: locked
                                    ? null
                                    : () => archiveAction(),
                                child: const Text('刷新归档'),
                              ),
                            ),
                          Wrap(
                            spacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ChoiceChip(
                                label: const Text(
                                  serverRecordsEnabled ? '全部记录' : '日记',
                                ),
                                selected:
                                    !album && !showArchive && !journalOnly,
                                onSelected: locked
                                    ? null
                                    : (_) => selectHistoryMode(),
                              ),
                              ChoiceChip(
                                avatar: const Icon(
                                  Icons.photo_library_outlined,
                                  size: 17,
                                ),
                                label: const Text('相册'),
                                selected: album,
                                onSelected: locked
                                    ? null
                                    : (_) => selectHistoryMode(photos: true),
                              ),
                              RecordDateFilter(
                                date: day,
                                onPick: locked ? null : pickDay,
                                onClear: locked || day == null
                                    ? null
                                    : () => setState(() => day = null),
                              ),
                              if (search.isNotEmpty)
                                InputChip(
                                  label: Text(
                                    search,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onDeleted: () => setState(() => search = ''),
                                ),
                            ],
                          ),
                          if ((search.isNotEmpty || album || showArchive) &&
                              timeline.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(22),
                              child: Text(
                                album
                                    ? '相册还没有照片或视频'
                                    : showArchive
                                    ? '还没有归档的往事'
                                    : '没有找到匹配的记录',
                                textAlign: TextAlign.center,
                              ),
                            ),
                        ],
                      ],
                    ],
                    if (composing &&
                        serverRecordsEnabled &&
                        editing == null) ...[
                      Text(switch (special) {
                        MomentKind.care => '孩子的家长和已开启照护的长辈可见，只有记录人能修改或删除。',
                        MomentKind.todo => '仅自己可见，保存后可指派给家人。',
                        MomentKind.letter => '仅自己可见，到期后可拆阅。',
                        MomentKind.anniversary => '仅自己可见，可设置每年提醒。',
                        _ => '仅自己可见，保存后可选择分享。',
                      }, style: Leaf.caption),
                      const SizedBox(height: 16),
                      if (modern && kind == '健康')
                        Row(
                          children: [
                            Expanded(child: _typePicker()),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              onPressed: busy
                                  ? null
                                  : () {
                                      FocusScope.of(context).unfocus();
                                      final page = ChildHomePage(
                                        ref.read(identityProvider),
                                        owner!,
                                        records: true,
                                      );
                                      Navigator.push<void>(
                                        context,
                                        MaterialPageRoute(builder: (_) => page),
                                      );
                                    },
                              icon: const Icon(
                                Icons.baby_changing_station_outlined,
                                size: 19,
                              ),
                              label: const Text('常用记录'),
                            ),
                          ],
                        )
                      else
                        _typePicker(),
                      SizedBox(height: special == null ? 8 : 20),
                    ],
                    if (letters)
                      FutureLetters(
                        key: _lettersKey,
                        owner: owner!,
                        current: stillHere,
                        expandedInitially: composing,
                        timeline: (
                          day: day,
                          query: search,
                          showAll: () => _filterDay(null),
                          onScheduled: _followDay,
                        ),
                      ),
                    if (serverRecordsEnabled && (tasks || inlineTasks))
                      TextButton.icon(
                        icon: const Icon(Icons.school_outlined),
                        label: const Text('课程与课次'),
                        onPressed: locked || busy
                            ? null
                            : () {
                                final repo = ref.read(identityProvider);
                                final account = owner!;
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        CourseSchedule(repo, account),
                                  ),
                                );
                              },
                      ),
                    if (tasks || taskRecords)
                      Todos(
                        repo: ref.read(identityProvider),
                        key: todoKey,
                        initialDay: taskRecords ? day : null,
                        composing: composing,
                        query: inlineTasks ? search : '',
                        onDayChanged: taskRecords ? _followDay : null,
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (stillHere() && id != owner) lock();
                          return stillHere() && id != null && id == owner;
                        },
                      ),
                    if (dates || view == DiaryView.anniversaries)
                      Anniversaries(
                        repo: ref.read(identityProvider),
                        key: dates
                            ? _anniversaryKey
                            : ValueKey((owner, revision)),
                        composing: composing,
                        timeline: dates
                            ? (
                                day: day,
                                query: search,
                                showAll: () => _filterDay(null),
                                onSaved: _followDay,
                              )
                            : null,
                        owner: owner!,
                        verify: () async {
                          final id = await ref
                              .read(identityProvider)
                              .diaryOwner();
                          if (stillHere() && id != owner) lock();
                          return stillHere() && id != null && id == owner;
                        },
                      ),
                    if (special == MomentKind.care) ..._care.composer(),
                    if (composing && special == null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (serverRecordsEnabled) ...[
                            if (editing != null) ...[
                              Text(
                                (shareSent(editing!) &&
                                            !shareStopped(editing!) ||
                                        mediaRecipients(editing!).isNotEmpty)
                                    ? '修改只保存到自己的记录，已分享的内容不会自动更新。'
                                    : '仅自己可见，保存后可选择分享。',
                                style: Leaf.caption,
                              ),
                              const SizedBox(height: 16),
                            ],
                            _accountRecordFields(stillHere),
                          ] else ...[
                            Row(
                              children: [
                                const Icon(
                                  Icons.lock_outline_rounded,
                                  size: 17,
                                  color: Leaf.green,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: const Text(
                                    '我的记录',
                                    style: Leaf.caption,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            const Text(
                              '仅自己可见，保存后可在时光里选择分享。',
                              style: Leaf.caption,
                            ),
                            const SizedBox(height: 18),
                            TextField(
                              key: const ValueKey('entryBody'),
                              controller: body,
                              enabled: !busy,
                              enableSuggestions: false,
                              autocorrect: false,
                              minLines: 6,
                              maxLines: 6,
                              maxLength: 500,
                              decoration: const InputDecoration(
                                labelText: '正文',
                                alignLabelWithHint: true,
                                hintText: '今天有哪些想留下的小事？',
                              ),
                            ),
                            const SizedBox(height: 8),
                            Surface(
                              padding: 4,
                              child: ExpansionTile(
                                title: const Text('记录选项'),
                                subtitle: Text(
                                  '$kind · ${subject.text.trim().isEmpty ? '自己' : subject.text.trim()} · 仅自己',
                                  style: Leaf.caption,
                                ),
                                childrenPadding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  10,
                                ),
                                children: [
                                  if (editing == null && !date) ...[
                                    DropdownButton<String>(
                                      value: kind,
                                      items: [
                                        for (final k in recordKinds)
                                          DropdownMenuItem(
                                            value: k,
                                            child: Text(k),
                                          ),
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
                                          (!backup || family == null))
                                        TextButton(
                                          onPressed: locked
                                              ? null
                                              : () => clipAction(),
                                          child: const Text(
                                            serverRecordsEnabled
                                                ? '选短视频并保存'
                                                : '选短视频并保存到本机',
                                          ),
                                        ),
                                      if (kind == '时光日记' &&
                                          videoStatus.isNotEmpty)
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
                                  if (editing == null &&
                                      prompts.containsKey(kind))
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
                                          icon: Icon(
                                            Icons.favorite_border_rounded,
                                          ),
                                          label: Text('约会'),
                                        ),
                                      ],
                                      selected: {date},
                                      onSelectionChanged:
                                          editing != null || busy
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
                                            selected = null;
                                            subject.clear();
                                          }),
                                    child: Text(
                                      selected == null
                                          ? '标记记录对象（不分享）'
                                          : '取消成员选择',
                                    ),
                                  ),
                                  if (!locked)
                                    for (final item in members.entries)
                                      ChoiceChip(
                                        label: Text(item.value),
                                        selected: selected == item.key,
                                        onSelected: (yes) => setState(() {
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
                                  if (editing != null)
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
                                                : () => setState(
                                                    () => event = null,
                                                  ),
                                            child: const Text('取消补记'),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                            if (photo != null ||
                                kind != '日记' ||
                                event != null ||
                                backup)
                              Text(
                                [
                                  kind,
                                  if (photo != null) '有图片',
                                  if (event != null) minuteLabel(event!),
                                  if (backup) '加入个人备份',
                                ].join(' · '),
                                style: Leaf.caption,
                              ),
                            const SizedBox(height: 12),
                            if (editing == null)
                              const Text(
                                '原件仅存本机，手机丢失或卸载可能无法找回。',
                                style: Leaf.caption,
                              ),
                            const SizedBox(height: 10),
                            FilledButton(
                              onPressed: busy ? null : save,
                              child: Text(
                                editing == null
                                    ? serverRecordsEnabled
                                          ? '保存'
                                          : '保存到本机'
                                    : '保存修改',
                              ),
                            ),
                          ],
                        ],
                      ),
                  ],
                  if (view == DiaryView.write && editing != null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : serverRecordsEnabled
                          ? _cancelCompose
                          : () => select(null),
                      child: const Text('取消修改'),
                    ),
                  if (status.isNotEmpty &&
                      !(modern && historyPage && status == '已保存'))
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Semantics(liveRegion: true, child: Text(status)),
                    ),
                  if (owner != null && regularHistory) ...[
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
                        key: ValueKey(owner),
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
                    if (month != null && visible.isEmpty)
                      const Text('这个月还没有时光日记'),
                    if (journalOnly &&
                        month == null &&
                        visible.isEmpty &&
                        day == null)
                      const Text('还没有时光日记。在「写日记」中选「时光日记」，写下文字即可。'),
                    if (modern &&
                        (!careOnly || _care.hasChildren) &&
                        sharedMedia.isEmpty &&
                        timeline.isEmpty &&
                        (!unrestricted ||
                            category != MomentKind.all ||
                            day != null ||
                            search.isNotEmpty))
                      Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          children: [
                            Icon(category.icon, size: 36, color: category.tone),
                            const SizedBox(height: 10),
                            Text(
                              search.isNotEmpty
                                  ? '没有找到匹配的记录'
                                  : !unrestricted
                                  ? (sentOnly ? '没有符合条件的已分享记录' : '没有符合条件的家人分享')
                                  : day != null
                                  ? DateUtils.isSameDay(day, DateTime.now())
                                        ? '今天还没有${category == MomentKind.all ? '' : category.label}记录'
                                        : '这一天没有符合条件的记录'
                                  : album
                                  ? '相册还没有照片或视频'
                                  : '还没有${category.label}记录',
                              textAlign: TextAlign.center,
                              style: Leaf.caption,
                            ),
                            TextButton(
                              onPressed: locked
                                  ? null
                                  : () => setState(() {
                                      if (day != null) {
                                        day = null;
                                      } else {
                                        category = MomentKind.all;
                                        sharing = MomentSharing.all;
                                        search = '';
                                        _care.refreshIfVisible();
                                      }
                                    }),
                              child: Text(day != null ? '查看所有日期' : '查看全部记录'),
                            ),
                          ],
                        ),
                      ),
                    if (!journalOnly &&
                        unrestricted &&
                        category == MomentKind.all &&
                        search.isEmpty &&
                        view == DiaryView.history &&
                        !showArchive &&
                        sharedMedia.isEmpty &&
                        timeline.isEmpty &&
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
                      Center(
                        child: Text(
                          serverRecordsEnabled ? '还没有记录' : '还没有日记',
                          style: Leaf.title,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Center(
                        child: Text(
                          serverRecordsEnabled
                              ? widget.guard == null
                                    ? '点右上角的加号，记录今天的生活。'
                                    : '点底部的「＋」，记录今天的生活。'
                              : '点右上角的笔，写下今天的小事。',
                          style: Leaf.caption,
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (!serverRecordsEnabled &&
                        owner != null &&
                        !showArchive &&
                        category == MomentKind.all &&
                        search.isEmpty &&
                        day == null)
                      FutureLetters(
                        key: ValueKey((owner, 'letterNotice')),
                        owner: owner!,
                        current: stillHere,
                        onDue: showFutureLetters,
                      ),
                    if (!modern && day != null && timeline.isEmpty)
                      const Text('这一天还没有记录'),
                  ],
                  if (regularHistory && owner != null)
                    if (modern)
                      ..._groupedMoments(
                        records: timeline,
                        category: category,
                        searching: search.isNotEmpty,
                        byDay: day != null,
                        buildCard: (entry) =>
                            _recordCard(entry, locked, stillHere),
                      )
                    else
                      for (final entry in timeline)
                        _recordCard(entry, locked, stillHere),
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
    this.loadBytes,
    this.opened,
    this.thumbnail = false,
    this.toggle,
    required this.active,
  });
  final Future<Uint8List?> Function(bool)? loadBytes;
  final Object? photo, digest;
  final bool original, thumbnail;
  final VoidCallback? toggle, opened;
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
      final remote = await widget.loadBytes?.call(full);
      if (remote != null) {
        next = await decodePhoto(remote, preview: !full);
      } else {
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
      }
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
      if (full && !failed) widget.opened?.call();

      loading = false;
      transform.value = Matrix4.identity();
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, _, child) {
      if (!widget.active()) return const SizedBox.shrink();
      if (widget.thumbnail) {
        if (failed || loading) {
          return ColoredBox(
            color: Leaf.mint,
            child: Center(
              child: Icon(
                failed ? Icons.broken_image_outlined : Icons.image_outlined,
                color: Leaf.green,
              ),
            ),
          );
        }
        return RawImage(image: image, fit: BoxFit.cover);
      }
      if (failed) {
        return Column(
          children: [
            const Text('原图缺失、损坏或暂不可用，请检查 NAS、权限或文件，故事仍保留'),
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

const _videoViewer = videoViewer;
