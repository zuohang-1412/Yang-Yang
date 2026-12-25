import 'moment_record.dart';
import 'moment.dart';
import '../app/design.dart';

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;

import 'task_week.dart' show pickRecordTime, recordDateLabel;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter/services.dart' show MethodChannel;

import '../api/client.g.dart' show AnniversaryState, PersonalArchive;
import 'account_storage.dart';
import 'identity/data/identity_repository.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

part 'personal_archive.dart';
part 'anniversary_alerts.dart';

// Treat calendar fields as UTC to avoid 23/25-hour local days.
int? daysSince(String input, DateTime now) {
  final day = DateTime.tryParse('${input}T00:00:00Z');
  if (day == null ||
      day.year < 1 ||
      day.toIso8601String().split('T').first != input) {
    return null;
  }
  final n = DateTime.utc(now.year, now.month, now.day).difference(day).inDays;
  return n < 0 ? null : n;
}

const _vault = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);
String _key(String owner, String kind) =>
    'anniversary.${sha256.convert(utf8.encode(owner))}.$kind';

const leads = [1, 3, 7, 30];
String _day(DateTime d) => d.toIso8601String().split('T').first;

class SpecialDay {
  const SpecialDay(this.id, this.title, this.date, this.lead, {this.minute});
  final String id, title, date;
  final int? lead;
  // Old reminders with no clock time retain their foreground-only behavior.
  final int? minute;

  DateTime occurrence(DateTime from) {
    final d = nextAnniversary(date, from);
    return DateTime(d.year, d.month, d.day);
  }

  bool matches(DateTime? filter, String query) =>
      (filter == null || DateUtils.isSameDay(filter, occurrence(filter))) &&
      '纪念日 $title $date'.toLowerCase().contains(query.trim().toLowerCase());

  String get reminderLabel => lead == null
      ? '不提醒'
      : lead == 0
      ? '当天'
      : '提前 $lead 天';

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'date': date,
    'lead': lead,
    if (minute != null) 'minute': minute,
  };
  factory SpecialDay.parse(Map<String, dynamic> value) {
    final item = SpecialDay(
      value['id'],
      value['title'],
      value['date'],
      value['lead'],
      minute: value['minute'],
    );
    if (item.id.isEmpty ||
        item.title.trim().isEmpty ||
        !_validDay(item.date) ||
        (item.minute != null &&
            (item.lead == null || item.minute! < 0 || item.minute! >= 1440)) ||
        (item.lead != null && item.lead != 0 && !leads.contains(item.lead))) {
      throw const FormatException();
    }
    return item;
  }
}

bool _validDay(String date) {
  final value = DateTime.tryParse('${date}T00:00:00Z');
  return value != null && value.year > 0 && _day(value) == date;
}

List<SpecialDay> _activeDates(Map<String, dynamic> data) {
  final items = [
    for (final kind in _kinds)
      if (data[kind] case final String date)
        SpecialDay.parse({
          'id': kind,
          'title': data['title.$kind'] ?? '$kind日',
          'date': date,
          'lead': int.tryParse(data['lead.$kind'] ?? ''),
          'minute': data['minute.$kind'],
        }),
    for (final item in data['extra'] ?? const []) SpecialDay.parse(item),
  ];
  if (items.map((e) => e.id).toSet().length != items.length) {
    throw const FormatException();
  }
  return items;
}

Future<List<SpecialDay>> specialDays(String owner) async =>
    _activeDates(await _dates(owner));

Future<String?> anniversary(String owner, String id) async =>
    (await specialDays(owner)).where((e) => e.id == id).firstOrNull?.date;
Future<int?> anniversaryLead(String owner, String id) async =>
    (await specialDays(owner)).where((e) => e.id == id).firstOrNull?.lead;

// UTC here represents calendar fields only, never an instant.
DateTime nextAnniversary(String date, DateTime now) {
  final original = DateTime.parse(date);
  final today = DateTime.utc(now.year, now.month, now.day);
  DateTime inYear(int year) {
    final d = DateTime.utc(year, original.month, original.day);
    return d.month == original.month ? d : d.subtract(const Duration(days: 1));
  }

  if (original.year > today.year) {
    return DateTime.utc(original.year, original.month, original.day);
  }
  final d = inYear(now.year);
  return d.isBefore(today) ? inYear(now.year + 1) : d;
}

String? anniversaryWindow(String date, int lead, DateTime now) {
  if (!_validDay(date)) return null;
  final d = nextAnniversary(date, now);
  final remaining = d
      .difference(DateTime.utc(now.year, now.month, now.day))
      .inDays;
  return (lead == 0 ? remaining == 0 : remaining > 0 && remaining <= lead)
      ? d.toIso8601String().split('T').first
      : null;
}

Future<Set<String>> dueAnniversaries(String owner, DateTime now) async {
  final result = <String>{};
  final snapshot = await _dates(owner);
  for (final entry in _activeDates(snapshot)) {
    final relation = snapshot['relation.${entry.id}'];
    if (entry.lead == null || (usesAnniversaryAlerts && entry.minute != null)) {
      continue;
    }
    final window = anniversaryWindow(entry.date, entry.lead!, now);
    if (window != null) {
      result.add(
        'anniversary:${entry.id}:$window${relation == null ? '' : ':$relation'}',
      );
    }
  }
  return result;
}

String _countdown(SpecialDay day, DateTime now) => switch (nextAnniversary(
  day.date,
  now,
).difference(DateTime.utc(now.year, now.month, now.day)).inDays) {
  0 => '今天',
  1 => '明天',
  final n => '$n 天后',
};

Widget anniversaryRow(
  SpecialDay day,
  DateTime now,
  VoidCallback? open, {
  Key? key,
}) => MomentRow(
  key: key,
  kind: MomentKind.anniversary,
  title: day.title,
  meta: _countdown(day, now),
  shared: false,
  reminder: day.minute != null && day.lead != null,
  onTap: open,
);

class Anniversaries extends StatefulWidget {
  const Anniversaries({
    super.key,
    this.repo,
    required this.owner,
    required this.verify,
    this.composing = false,
    this.timeline,
    this.detailId,
  });
  final String? detailId;
  final bool composing;
  final ({
    DateTime? day,
    String query,
    VoidCallback showAll,
    ValueChanged<DateTime> onSaved,
  })?
  timeline;
  final IdentityRepository? repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<Anniversaries> createState() => AnniversariesState();
}

class AnniversariesState extends State<Anniversaries>
    with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && reveal) {
      setState(() => reveal = false);
    }
    if (state == AppLifecycleState.resumed && !saving) unawaited(load());
  }

  Map<String, dynamic> past = {};
  Map<String, String> pending = {};
  bool reveal = false;
  List<SpecialDay>? days;
  String? error;
  bool busy = false;
  bool saving = false;
  int loadTicket = 0;
  String? alertIssue;
  final _editor = GlobalKey<_DayEditorState>();
  bool get hasDraft => _editor.currentState?.hasDraft ?? false;
  Timer? timer;
  void changed() {
    if (mounted) load(check: false);
  }

  Future<bool> checkOnline() async {
    try {
      final repo = widget.repo;
      if (repo != null) await checkArchive(repo, widget.owner);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> change(String key, bool? hidden) async {
    if (hidden == null &&
        await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('删除这条个人回忆？'),
                content: const Text('将删除账号下的这条纪念日。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: const Text('取消'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('确认删除'),
                  ),
                ],
              ),
            ) !=
            true) {
      return;
    }
    if (!mounted || !await widget.verify() || !mounted) return;
    setState(() => busy = true);
    try {
      await editMemory(widget.owner, key, hidden);
      await load(check: false);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = '操作失败，请重试';
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dateChanges.addListener(changed);
    load();
    timer = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dateChanges.removeListener(changed);
    timer?.cancel();
    super.dispose();
  }

  Future<void> load({bool check = true}) async {
    final ticket = ++loadTicket;
    try {
      final online = !check || await checkOnline();
      final data = await _dates(widget.owner);
      final rows = _activeDates(data);
      if (!mounted || ticket != loadTicket) return;
      final issue = online && check && usesAnniversaryAlerts
          ? await syncAnniversaryAlerts(
              widget.owner,
              verify: widget.verify,
              read: (_) async => rows,
            )
          : null;
      if (!mounted || ticket != loadTicket) return;
      setState(() {
        days = rows;
        if (check) alertIssue = issue;
        past = data['past'];
        pending = {
          for (final name in _kinds)
            if (data['pending.$name'] case final String value) name: value,
        };
        error = online ? null : '离线或尚未核对关系，暂停纪念日通知';
      });
    } catch (_) {
      if (mounted && ticket == loadTicket) {
        setState(() {
          error = serverRecordsEnabled
              ? '暂时无法读取纪念日，请检查网络后重试。'
              : '无法读取本机纪念日，请重试。';
        });
      }
    } finally {
      if (mounted && busy && !saving && ticket == loadTicket) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> edit([SpecialDay? entry]) async {
    if (busy || days == null || saving) return;
    final original = jsonEncode(days);
    final generation = _dateChanges.value;
    final revision = IdentityRepository.sessionRevision.value;
    final result = await showModalBottomSheet<({SpecialDay? value})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, value, _) => value != revision
            ? const SizedBox.shrink()
            : _DayEditor(entry, widget.timeline?.day),
      ),
    );
    if (result == null ||
        !mounted ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    await _saveDay(entry, result.value, original, generation);
  }

  Future<bool> _saveDay(
    SpecialDay? entry,
    SpecialDay? value,
    String original,
    int generation,
  ) async {
    if (busy || saving || days == null) return false;
    final revision = IdentityRepository.sessionRevision.value;
    setState(() {
      busy = saving = true;
      error = null;
      loadTicket++;
    });
    try {
      // The two original relationship dates keep their stable keys. Additional
      // personal events, including duplicate titles, retain independent IDs.
      final preset = _kinds
          .where(
            (k) =>
                '$k日' == value?.title &&
                !days!.any((e) => e.id == k) &&
                !pending.containsKey(k),
          )
          .firstOrNull;
      final id = entry?.id ?? preset ?? value!.id;
      final linked = _kinds.contains(id);
      final repo = widget.repo;
      PersonalArchive? snapshot;
      if (linked && value != null && repo != null) {
        try {
          snapshot = await checkArchive(repo, widget.owner);
        } catch (_) {}
      }
      final online = snapshot != null || repo == null;
      if (serverRecordsEnabled && linked && value != null && !online) {
        throw StateError('relationship unavailable');
      }
      final pairs = snapshot?.active ?? [];
      if (pairs.length > 1) throw StateError('ambiguous relationship');
      if (!mounted ||
          !await widget.verify() ||
          !mounted ||
          revision != IdentityRepository.sessionRevision.value) {
        return false;
      }
      var stale = false;
      late List<SpecialDay> updated;
      await _update(widget.owner, (data) {
        if (!mounted ||
            revision != IdentityRepository.sessionRevision.value ||
            generation != _dateChanges.value ||
            jsonEncode(_activeDates(data)) != original ||
            data['pending.$id'] != pending[id]) {
          stale = true;
          return false;
        }
        if (!linked) {
          data['extra'] = [
            for (final e in _activeDates(data))
              if (!_kinds.contains(e.id) && e.id != id) e.toJson(),
            if (value != null) value.toJson(),
          ];
        } else if (value == null) {
          for (final field in [
            id,
            'relation.$id',
            'lead.$id',
            'minute.$id',
            'pending.$id',
            'title.$id',
          ]) {
            data.remove(field);
          }
        } else if (!online &&
            (entry?.date != value.date ||
                entry?.title != value.title ||
                value.lead != null)) {
          data['pending.$id'] = value.date;
          data.remove('lead.$id');
          data.remove('minute.$id');
        } else if (!online) {
          data.remove('lead.$id');
          data.remove('minute.$id');
        } else {
          data.remove('pending.$id');
          data[id] = value.date;
          data['title.$id'] = value.title;
          data['relation.$id'] = pairs.firstOrNull?.relation;
          data['lead.$id'] = value.lead?.toString();
          if (value.minute == null) {
            data.remove('minute.$id');
          } else {
            data['minute.$id'] = value.minute;
          }
        }
        updated = _activeDates(data);
        return true;
      });
      if (!mounted) return false;
      if (!stale) {
        alertIssue = await syncAnniversaryAlerts(
          widget.owner,
          verify: widget.verify,
          requestPermission: value?.minute != null,
          read: (_) async => updated,
        );
      }
      if (!mounted) return false;
      await load(check: false);
      if (!mounted) return false;
      if (stale) {
        setState(() => error = '纪念日已变化，请重新核对。');
      } else if (pending.containsKey(id)) {
        setState(() => error = '已离线暂存，联网后请核对并保存');
      } else if (value != null &&
          widget.timeline != null &&
          entry?.date != value.date) {
        final timeline = widget.timeline!;
        final selected = timeline.day;
        timeline.onSaved(
          selected != null && value.matches(selected, '')
              ? selected
              : value.occurrence(DateTime.now()),
        );
      }
      return !stale;
    } catch (_) {
      if (mounted) setState(() => error = '修改未能确认，请重新读取后核对。');
      return false;
    } finally {
      if (mounted) setState(() => busy = saving = false);
    }
  }

  Widget editPage(SpecialDay day) {
    final key = GlobalKey<_DayEditorState>();
    final original = jsonEncode(days);
    final generation = _dateChanges.value;
    final revision = IdentityRepository.sessionRevision.value;
    return RecordEditPage<SpecialDay>(
      kind: MomentKind.anniversary,
      hint: '仅自己可见，可设置每年提醒。',
      hasDraft: () => key.currentState?.hasDraft ?? false,
      fields: (save) => _DayEditor(day, null, key: key, onSubmit: save),
      onSave: (value) async {
        if (!mounted || revision != IdentityRepository.sessionRevision.value) {
          return '账号已变化，请重新打开纪念日。';
        }
        final saved = await _saveDay(day, value, original, generation);
        return saved ? null : error ?? '未能保存，请重新核对纪念日。';
      },
    );
  }

  Future<void> deleteDay(SpecialDay day) async {
    final original = jsonEncode(days);
    final generation = _dateChanges.value;
    final revision = IdentityRepository.sessionRevision.value;
    if (!await _confirmDeleteAnniversary(context) ||
        !mounted ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    final saved = await _saveDay(day, null, original, generation);
    if (saved &&
        mounted &&
        widget.detailId != null &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Widget dayDetail(SpecialDay day, DateTime now) => RecordPage(
    kind: MomentKind.anniversary,
    title: day.title,
    date: day.date,
    actions: Row(
      children: [
        RecordLink.edit(
          identity: (widget.owner, day.id),
          locked: busy,
          page: () => editPage(day),
        ),
        recordAction('删除记录', () => deleteDay(day), locked: busy, danger: true),
      ],
    ),
    children: [
      Text(_countdown(day, now), style: Leaf.title.copyWith(color: Leaf.green)),
      if (daysSince(day.date, now) case final n? when n > 0)
        Text('已过 $n 天', style: Leaf.caption),
      const SizedBox(height: 18),
      Text(
        day.minute == null
            ? day.reminderLabel
            : '${day.reminderLabel} ${_clockLabel(day.minute!)}',
      ),
      if (error != null) Text(error!, style: Leaf.caption),
      if (alertIssue != null) Text(alertIssue!, style: Leaf.caption),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    if (widget.detailId case final id?) {
      final day = days?.where((item) => item.id == id).firstOrNull;
      return day == null
          ? RecordStatus(
              MomentKind.anniversary,
              message: days == null ? error : '纪念日已移除',
            )
          : dayDetail(day, now);
    }
    final timeline = widget.timeline;
    if (widget.composing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (days == null && error == null) const LinearProgressIndicator(),
          if (error != null)
            TextButton(onPressed: busy ? null : load, child: Text(error!)),
          AbsorbPointer(
            absorbing: busy,
            child: _DayEditor(
              null,
              timeline?.day,
              key: _editor,
              canSave: days != null && !busy,
              onSubmit: (value) =>
                  _saveDay(null, value, jsonEncode(days), _dateChanges.value),
            ),
          ),
          if (saving) const LinearProgressIndicator(),
        ],
      );
    }
    final rows =
        [
          ...?days?.where(
            (item) =>
                timeline == null || item.matches(timeline.day, timeline.query),
          ),
        ]..sort(
          (a, b) => nextAnniversary(
            a.date,
            now,
          ).compareTo(nextAnniversary(b.date, now)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (timeline == null) ...[
          Landscape(
            asset: 'sea',
            color: Leaf.cream,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Mark(
                  Icons.favorite_rounded,
                  tint: Leaf.blush,
                  tone: Leaf.clay,
                ),
                const SizedBox(height: 14),
                Text(rows.isEmpty ? '记住重要的日子' : '我的纪念日', style: Leaf.title),
                const SizedBox(height: 4),
                const Text('仅自己可见', style: Leaf.caption),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: busy || days == null ? null : () => edit(),
            icon: const Icon(Icons.add_rounded),
            label: const Text('添加纪念日'),
          ),
        ] else if (days == null && error == null)
          const LinearProgressIndicator(),
        if (alertIssue != null)
          TextButton.icon(
            icon: const Icon(Icons.notifications_off_outlined),
            onPressed: busy ? null : load,
            label: Text(alertIssue!, style: const TextStyle(color: Leaf.clay)),
          ),
        if (error != null)
          TextButton(onPressed: busy ? null : load, child: Text(error!)),
        for (final item in pending.entries)
          TextButton(
            onPressed: busy
                ? null
                : () => edit(
                    SpecialDay(item.key, '${item.key}日', item.value, null),
                  ),
            child: Text('待核对 · ${item.key}日 · ${item.value} · 不参与提醒'),
          ),
        if (timeline != null && days != null && rows.isEmpty) ...[
          const SizedBox(height: 24),
          const Icon(Icons.cake_outlined, color: Leaf.clay, size: 32),
          const SizedBox(height: 10),
          Text(
            timeline.query.isNotEmpty
                ? '没有匹配的纪念日'
                : days!.isEmpty
                ? '还没有纪念日，点底部「＋」添加'
                : '这一天没有纪念日',
            textAlign: TextAlign.center,
            style: Leaf.caption,
          ),
          if (timeline.day != null && (days!.isNotEmpty || past.isNotEmpty))
            TextButton(
              onPressed: timeline.showAll,
              child: const Text('查看所有纪念日'),
            ),
        ] else if (days != null && rows.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Text('搬家的第一天、毕业日，或是和宠物相遇的那天，都可以记在这里。', style: Leaf.caption),
          ),
        for (final day in rows)
          if (timeline != null)
            RecordLink(
              key: ValueKey(day.id),
              row: (open) => anniversaryRow(day, now, busy ? null : open),
              detail: (_) => dayDetail(day, now),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Surface(
                padding: 0,
                child: ListTile(
                  key: ValueKey(day.id),
                  onTap: busy ? null : () => edit(day),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  title: Text(
                    day.title,
                    style: Leaf.title.copyWith(fontSize: 17),
                  ),
                  subtitle: Text(
                    [
                      day.date,
                      if (daysSince(day.date, now) case final n? when n > 0)
                        '已过 $n 天',
                      if (day.lead != null)
                        day.minute == null
                            ? day.reminderLabel
                            : '${day.reminderLabel} ${_clockLabel(day.minute!)}',
                    ].join(' · '),
                    style: Leaf.caption,
                  ),
                  trailing: Text(
                    _countdown(day, now),
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: Leaf.green,
                    ),
                  ),
                ),
              ),
            ),
        if (timeline == null ||
            (timeline.day == null && timeline.query.isEmpty)) ...[
          if (past.isNotEmpty) ...[
            const Section('个人回忆 · 往事归档'),
            const Text('仅自己可见。关系解除后，旧日期会收进这里。'),
          ],
          if (past.values.any((v) => v['hidden'] == true))
            TextButton(
              onPressed: () => setState(() => reveal = !reveal),
              child: Text(reveal ? '收起已隐藏' : '查看已隐藏'),
            ),
          for (final e in past.entries)
            if (reveal || e.value['hidden'] != true)
              Surface(
                child: Column(
                  children: [
                    Text(
                      '${e.value["title"] ?? "${e.value['kind']}日"} · ${e.value["date"]}',
                    ),
                    Wrap(
                      children: [
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => change(e.key, !e.value['hidden']),
                          child: Text(e.value['hidden'] ? '取消隐藏' : '隐藏'),
                        ),
                        TextButton(
                          onPressed: busy ? null : () => change(e.key, null),
                          child: const Text('删除回忆'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
        ],
      ],
    );
  }
}

Future<bool> _confirmDeleteAnniversary(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除这条纪念日？'),
        content: const Text('同时取消这条提醒，其他纪念日不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认删除', style: TextStyle(color: Leaf.clay)),
          ),
        ],
      ),
    ) ??
    false;

class _DayEditor extends StatefulWidget {
  const _DayEditor(
    this.day,
    this.initialDate, {
    super.key,
    this.onSubmit,
    this.canSave = true,
  });
  final ValueChanged<SpecialDay>? onSubmit;
  final bool canSave;
  final DateTime? initialDate;
  final SpecialDay? day;
  @override
  State<_DayEditor> createState() => _DayEditorState();
}

class _DayEditorState extends State<_DayEditor> {
  late final title = TextEditingController(text: widget.day?.title);
  late DateTime? date = DateTime.tryParse(widget.day?.date ?? '');
  late int? lead = widget.day?.lead;
  late int? minute = widget.day?.minute;
  bool get hasDraft =>
      title.text != (widget.day?.title ?? '') ||
      (date == null ? null : _day(date!)) != widget.day?.date ||
      lead != widget.day?.lead ||
      (lead != null && minute != widget.day?.minute);
  Future<void> pickTime() async {
    final value = minute ?? 540;
    final time = await pickRecordTime(
      context,
      TimeOfDay(hour: value ~/ 60, minute: value % 60),
      helpText: '提醒时间',
    );
    if (time != null && mounted) {
      setState(() => minute = time.hour * 60 + time.minute);
    }
  }

  String? error;
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: date ?? widget.initialDate ?? DateTime.now(),
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      helpText: '选择纪念日',
      confirmText: '确定',
      cancelText: '取消',
    );
    if (picked != null && mounted) {
      setState(() {
        date = picked;
        error = null;
      });
    }
  }

  Future<void> remove() async {
    final ok = await _confirmDeleteAnniversary(context);
    if (ok && mounted) Navigator.pop(context, (value: null));
  }

  void save() {
    final name = title.text.trim();
    if (name.isEmpty || date == null) {
      setState(() => error = name.isEmpty ? '请填写纪念日名称' : '请选择日期');
      return;
    }
    final id = widget.day?.id ?? const Uuid().v4();
    final value = SpecialDay(
      id,
      name,
      _day(date!),
      lead,
      minute: lead == null ? null : minute,
    );
    if (widget.onSubmit case final submit?) {
      FocusScope.of(context).unfocus();
      submit(value);
    } else {
      Navigator.pop(context, (value: value));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fields = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onSubmit == null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.day == null ? '添加纪念日' : '编辑纪念日',
                  style: Leaf.title,
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                tooltip: '关闭',
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: title,
          maxLength: 30,
          decoration: const InputDecoration(
            labelText: '纪念日名称',
            hintText: '例如，搬进新家',
          ),
        ),
        if (widget.day == null)
          Wrap(
            spacing: 8,
            children: [
              for (final label in ['相识日', '领证日', '生日', '毕业日'])
                ActionChip(
                  label: Text(label),
                  onPressed: () => setState(() {
                    title.text = label;
                    error = null;
                  }),
                ),
            ],
          ),
        const SizedBox(height: 14),
        Surface(
          padding: 0,
          child: ListTile(
            leading: const Icon(Icons.calendar_today_outlined),
            title: Text(date == null ? '选择日期' : recordDateLabel(date!)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: pick,
          ),
        ),
        const SizedBox(height: 20),
        const Text('每年提醒', style: Leaf.title),
        Wrap(
          spacing: 7,
          children: [
            for (final n in <int?>[null, 0, ...leads])
              ChoiceChip(
                label: Text(
                  n == null
                      ? '不提醒'
                      : n == 0
                      ? '当天'
                      : '提前 $n 天',
                ),
                selected: lead == n,
                onSelected: (_) => setState(() {
                  lead = n;
                  if (n != null && usesAnniversaryAlerts) minute ??= 540;
                }),
              ),
          ],
        ),
        if (lead != null && usesAnniversaryAlerts)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.notifications_none_rounded),
            title: const Text('提醒时间'),
            trailing: Text(
              minute == null ? '设置本机通知' : _clockLabel(minute!),
              style: const TextStyle(
                color: Leaf.green,
                fontWeight: FontWeight.w600,
              ),
            ),
            onTap: pickTime,
          ),
        if (lead != null && minute != null && usesAnniversaryAlerts)
          Text(
            [
              if (date != null)
                '下次提醒 ${_alertLabel(SpecialDay('', '', _day(date!), lead, minute: minute), DateTime.now())}',
              '按本地时间通知，不显示纪念日名称。',
              if (date?.month == 2 && date?.day == 29) '平年按 2 月 28 日计算。',
            ].join('\n'),
            style: Leaf.caption,
          )
        else if (lead != null)
          const Text(
            '前台检查提醒。系统通知需开启「到期」并允许通知。闰日遇平年按 2 月 28 日提醒。',
            style: Leaf.caption,
          ),
        if (error != null)
          Text(error!, style: const TextStyle(color: Leaf.clay)),
        const SizedBox(height: 18),
        FilledButton(
          onPressed: widget.canSave ? save : null,
          child: Text(
            widget.day != null && widget.onSubmit != null ? '保存修改' : '保存纪念日',
          ),
        ),
        if (widget.day != null && widget.onSubmit == null)
          TextButton(
            onPressed: remove,
            child: const Text('删除纪念日', style: TextStyle(color: Leaf.clay)),
          ),
      ],
    );
    if (widget.onSubmit != null) return fields;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        6,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 24,
      ),
      child: fields,
    );
  }
}
