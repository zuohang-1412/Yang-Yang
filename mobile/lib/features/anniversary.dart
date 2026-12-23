import '../app/design.dart';

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

import 'package:flutter/services.dart' show MethodChannel;

import '../api/client.g.dart' show PersonalArchive;
import 'identity/data/identity_repository.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

part 'personal_archive.dart';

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
  const SpecialDay(this.id, this.title, this.date, this.lead);
  final String id, title, date;
  final int? lead;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'date': date,
    'lead': lead,
  };
  factory SpecialDay.parse(Map<String, dynamic> value) {
    final item = SpecialDay(
      value['id'],
      value['title'],
      value['date'],
      value['lead'],
    );
    if (item.id.isEmpty ||
        item.title.trim().isEmpty ||
        !_validDay(item.date) ||
        (item.lead != null && !leads.contains(item.lead))) {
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
  return remaining > 0 && remaining <= lead
      ? d.toIso8601String().split('T').first
      : null;
}

Future<Set<String>> dueAnniversaries(String owner, DateTime now) async {
  final result = <String>{};
  final snapshot = await _dates(owner);
  for (final entry in _activeDates(snapshot)) {
    final relation = snapshot['relation.${entry.id}'];
    if (entry.lead == null) continue;
    final window = anniversaryWindow(entry.date, entry.lead!, now);
    if (window != null) {
      result.add(
        'anniversary:${entry.id}:$window${relation == null ? '' : ':$relation'}',
      );
    }
  }
  return result;
}

class Anniversaries extends StatefulWidget {
  const Anniversaries({
    super.key,
    this.repo,
    required this.owner,
    required this.verify,
  });
  final IdentityRepository? repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<Anniversaries> createState() => _AnniversariesState();
}

class _AnniversariesState extends State<Anniversaries>
    with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && reveal) {
      setState(() => reveal = false);
    }
    if (state == AppLifecycleState.resumed) unawaited(checkOnline());
  }

  Map<String, dynamic> past = {};
  Map<String, String> pending = {};
  bool reveal = false;
  List<SpecialDay>? days;
  String? error;
  bool busy = false;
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
                content: const Text('只删除本机的这条纪念日，无法恢复，不影响对方。'),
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
    try {
      final online = !check || await checkOnline();
      final data = await _dates(widget.owner);
      final rows = _activeDates(data);
      if (!mounted) return;
      setState(() {
        days = rows;
        past = data['past'];
        pending = {
          for (final name in _kinds)
            if (data['pending.$name'] case final String value) name: value,
        };
        error = online ? null : '离线或尚未核对关系，暂停纪念日通知';
      });
    } catch (_) {
      if (mounted) setState(() => error = '无法读取本机纪念日，请重试。');
    } finally {
      if (mounted && busy) setState(() => busy = false);
    }
  }

  Future<void> edit([SpecialDay? entry]) async {
    if (busy || days == null) return;
    final original = jsonEncode(days);
    final generation = _dateChanges.value;
    final revision = IdentityRepository.sessionRevision.value;
    final result = await showModalBottomSheet<({SpecialDay? value})>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (_, value, _) =>
            value != revision ? const SizedBox.shrink() : _DayEditor(entry),
      ),
    );
    if (result == null ||
        !mounted ||
        revision != IdentityRepository.sessionRevision.value) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final value = result.value;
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
      final pairs = snapshot?.active ?? [];
      if (pairs.length > 1) throw StateError('ambiguous relationship');
      if (!mounted ||
          !await widget.verify() ||
          !mounted ||
          revision != IdentityRepository.sessionRevision.value) {
        return;
      }
      var stale = false;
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
        } else if (!online) {
          data.remove('lead.$id');
        } else {
          data.remove('pending.$id');
          data[id] = value.date;
          data['title.$id'] = value.title;
          data['relation.$id'] = pairs.firstOrNull?.relation;
          data['lead.$id'] = value.lead?.toString();
        }
        return true;
      });
      if (!mounted) return;
      await load(check: false);
      if (!mounted) return;
      if (stale) {
        setState(() => error = '纪念日已变化，请重新核对。');
      } else if (pending.containsKey(id)) {
        setState(() => error = '已离线暂存，联网后请核对并保存');
      }
    } catch (_) {
      if (mounted) setState(() => error = '修改未能确认，请重新读取后核对。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    final rows = [...?days]
      ..sort(
        (a, b) => nextAnniversary(
          a.date,
          now,
        ).compareTo(nextAnniversary(b.date, now)),
      );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
              const Text('仅自己可见 · 保存在本机', style: Leaf.caption),
            ],
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: busy || days == null ? null : () => edit(),
          icon: const Icon(Icons.add_rounded),
          label: const Text('添加纪念日'),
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
        if (days != null && rows.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 22),
            child: Text('搬家的第一天、毕业日，或是和宠物相遇的那天，都可以记在这里。', style: Leaf.caption),
          ),
        for (final day in rows)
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
                    if (day.lead != null) '提前 ${day.lead} 天',
                  ].join(' · '),
                  style: Leaf.caption,
                ),
                trailing: Text(
                  switch (nextAnniversary(
                    day.date,
                    now,
                  ).difference(today).inDays) {
                    0 => '今天',
                    1 => '明天',
                    final n => '$n 天后',
                  },
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Leaf.green,
                  ),
                ),
              ),
            ),
          ),
        const Section('个人回忆 · 往事归档'),
        const Text('仅自己在本机查看。关系解除后，旧日期不再提醒，也不会分享给新伴侣。'),
        if (past.isEmpty) const Text('还没有归档的纪念日'),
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
    );
  }
}

class _DayEditor extends StatefulWidget {
  const _DayEditor(this.day);
  final SpecialDay? day;
  @override
  State<_DayEditor> createState() => _DayEditorState();
}

class _DayEditorState extends State<_DayEditor> {
  late final title = TextEditingController(text: widget.day?.title);
  late DateTime? date = DateTime.tryParse(widget.day?.date ?? '');
  late int? lead = widget.day?.lead;
  String? error;
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: date ?? DateTime.now(),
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
    final ok = await showDialog<bool>(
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
    );
    if (ok == true && mounted) Navigator.pop(context, (value: null));
  }

  void save() {
    final name = title.text.trim();
    if (name.isEmpty || date == null) {
      setState(() => error = name.isEmpty ? '请填写纪念日名称' : '请选择日期');
      return;
    }
    final id = widget.day?.id ?? const Uuid().v4();
    Navigator.pop(context, (value: SpecialDay(id, name, _day(date!), lead)));
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(
      20,
      6,
      20,
      MediaQuery.viewInsetsOf(context).bottom + 24,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
            title: Text(date == null ? '选择日期' : _day(date!)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: pick,
          ),
        ),
        const SizedBox(height: 20),
        const Text('每年提醒', style: Leaf.title),
        Wrap(
          spacing: 7,
          children: [
            for (final n in <int?>[null, ...leads])
              ChoiceChip(
                label: Text(n == null ? '不提醒' : '提前 $n 天'),
                selected: lead == n,
                onSelected: (_) => setState(() => lead = n),
              ),
          ],
        ),
        if (lead != null)
          const Text(
            '前台检查提醒。系统通知需开启「到期」并允许通知。闰日遇平年按 2 月 28 日提醒。',
            style: Leaf.caption,
          ),
        if (error != null)
          Text(error!, style: const TextStyle(color: Leaf.clay)),
        const SizedBox(height: 18),
        FilledButton(onPressed: save, child: const Text('保存纪念日')),
        if (widget.day != null)
          TextButton(
            onPressed: remove,
            child: const Text('删除纪念日', style: TextStyle(color: Leaf.clay)),
          ),
      ],
    ),
  );
}
