import '../app/design.dart';

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter/services.dart' show MethodChannel;

import '../api/client.g.dart' show PersonalArchive;
import 'identity/data/identity_repository.dart';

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
Future<String?> anniversary(String owner, String kind) async =>
    (await _dates(owner))[kind];

const leads = [1, 3, 7, 30];

Future<int?> anniversaryLead(String owner, String kind) async {
  final n = int.tryParse((await _dates(owner))['lead.$kind'] ?? '');
  return leads.contains(n) ? n : null;
}

// UTC here represents calendar fields only, never an instant.
DateTime nextAnniversary(String date, DateTime now) {
  final original = DateTime.parse(date);
  final today = DateTime.utc(now.year, now.month, now.day);
  DateTime inYear(int year) {
    final d = DateTime.utc(year, original.month, original.day);
    return d.month == original.month ? d : d.subtract(const Duration(days: 1));
  }

  final d = inYear(now.year);
  return d.isBefore(today) ? inYear(now.year + 1) : d;
}

String? anniversaryWindow(String date, int lead, DateTime now) {
  if (daysSince(date, now) == null) return null;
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
  for (final kind in ['相识', '领证']) {
    final lead = int.tryParse(snapshot['lead.$kind'] ?? '');
    if (lead == null || !leads.contains(lead)) continue;
    final date = snapshot[kind];
    if (date == null) continue;
    final window = anniversaryWindow(date, lead, now);
    final relation = snapshot['relation.$kind'];
    if (window != null) {
      result.add(
        'anniversary:$kind:$window${relation == null ? '' : ':$relation'}',
      );
    }
  }
  return result;
}

class Anniversaries extends StatefulWidget {
  const Anniversaries({
    super.key,
    required this.repo,
    this.family,
    required this.owner,
    required this.verify,
  });
  final String? family;
  final IdentityRepository repo;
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

  final reminders = <String, int?>{};
  final pending = <String, String?>{};
  final dates = <String, String?>{};
  final input = TextEditingController();
  String kind = '相识', message = '';
  bool busy = true;
  late final Timer timer;
  Map<String, dynamic> past = {};
  bool reveal = false;
  void changed() {
    if (mounted) load(check: false);
  }

  Future<bool> checkOnline() async {
    try {
      await checkArchive(widget.repo, widget.owner);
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
          message = '操作失败，请重试';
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
    timer.cancel();
    input.dispose();
    super.dispose();
  }

  Future<void> load({bool check = true}) async {
    try {
      if (check && !await checkOnline()) message = '离线或尚未核对关系，暂停纪念日通知';
      final snapshot = await _dates(widget.owner);
      past = snapshot['past'];
      for (final name in ['相识', '领证']) {
        pending[name] = snapshot['pending.$name'];
        reminders[name] = await anniversaryLead(widget.owner, name);
        dates[name] = await anniversary(widget.owner, name);
      }
      if (mounted) {
        setState(() {
          input.text = pending[kind] ?? dates[kind] ?? '';
          busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '读取失败，请重新打开');
    }
  }

  Future<void> configure(int? lead) async {
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await widget.verify() || !mounted) return;
      final old = dates[kind];
      if ((lead != null && !await checkOnline()) ||
          old == null ||
          await anniversary(widget.owner, kind) != old) {
        throw StateError('changed');
      }
      await saveDateField(widget.owner, 'lead.$kind', lead?.toString());
      if (mounted) {
        setState(() {
          reminders[kind] = lead;
          message = lead == null ? '已取消$kind日提醒' : '已保存$kind日提醒';
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '设置失败，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget options(String date) {
    final lead = reminders[kind];
    final now = DateTime.now();
    final target = nextAnniversary(date, now);
    final today = DateTime.utc(now.year, now.month, now.day);
    final next = target == today
        ? nextAnniversary(date, today.add(const Duration(days: 1)))
        : target;
    String label(DateTime day) => day.toIso8601String().split('T').first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lead == null
              ? '$kind日提醒未开启'
              : '$kind日 · 提前 $lead 天 · ${anniversaryWindow(date, lead, now) != null ? "已到提醒期" : "从 ${label(next.subtract(Duration(days: lead)))} 起"}',
        ),
        const Text(
          '每年按本机日期，纪念日前首次进入前台或前台每分钟检查。系统通知需授权并打开提醒中的「到期」，沿用其静默时段。平年按 2 月 28 日纪念闰日。',
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final days in leads)
              ChoiceChip(
                label: Text('提前 $days 天'),
                selected: lead == days,
                onSelected: busy ? null : (_) => configure(days),
              ),
            if (lead != null)
              TextButton(
                onPressed: busy ? null : () => configure(null),
                child: Text('取消$kind日提醒'),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> save() async {
    final value = input.text.trim();
    if (daysSince(value, DateTime.now()) == null) {
      setState(() => message = '请按 YYYY-MM-DD 填写今天或之前的有效日期');
      return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await widget.verify() || !mounted) return;
      final revision = _dateChanges.value;
      PersonalArchive? snapshot;
      try {
        snapshot = await checkArchive(widget.repo, widget.owner);
      } catch (_) {}
      final online = snapshot != null;
      final pairs = snapshot?.active ?? [];
      final pair =
          pairs.where((p) => p.family == widget.family).firstOrNull ??
          (widget.family == null && pairs.length == 1 ? pairs.single : null);
      if (online && pairs.isNotEmpty && pair == null) {
        if (mounted) setState(() => message = '请先切换到对应的伴侣家庭再保存');
        return;
      }
      if (revision != _dateChanges.value ||
          !mounted ||
          input.text.trim() != value) {
        throw StateError('changed');
      }
      await _update(widget.owner, (data) {
        if (online) {
          data.remove('pending.$kind');
          if (data['relation.$kind'] != pair?.relation) {
            data.remove('lead.$kind');
          }
          data['relation.$kind'] = pair?.relation;
          data[kind] = value;
        } else {
          data['pending.$kind'] = value;
          data.remove('lead.$kind');
        }
        return true;
      });
      final lead = await anniversaryLead(widget.owner, kind);
      if (mounted) {
        setState(() {
          reminders[kind] = lead;
          if (online) {
            dates[kind] = value;
            pending[kind] = null;
          } else {
            pending[kind] = value;
            reminders[kind] = null;
          }
          message = online ? '已保存到本机' : '已离线暂存，联网后请核对并保存';
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '请联网核对关系后重新保存');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Landscape(
        asset: 'sea',
        color: Leaf.cream,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Mark(Icons.favorite_rounded, tint: Leaf.blush, tone: Leaf.clay),
            SizedBox(height: 18),
            Text('我们的纪念日', style: Leaf.title),
          ],
        ),
      ),
      const SizedBox(height: 18),
      for (final entry in dates.entries)
        if (entry.value != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Surface(
              child: Text(
                '${entry.key}日 · ${entry.value} · 已过 ${daysSince(entry.value!, DateTime.now()) ?? "—"} 天',
              ),
            ),
          ),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: '相识', label: Text('相识日')),
          ButtonSegment(value: '领证', label: Text('领证日')),
        ],
        selected: {kind},
        onSelectionChanged: busy
            ? null
            : (s) => setState(() {
                kind = s.single;
                input.text = pending[kind] ?? dates[kind] ?? '';
                message = '';
              }),
      ),
      const SizedBox(height: 18),
      TextField(
        controller: input,
        enabled: !busy,
        decoration: InputDecoration(labelText: '$kind日（YYYY-MM-DD）'),
        onChanged: (_) => setState(() => message = ''),
      ),
      const SizedBox(height: 14),
      FilledButton(onPressed: busy ? null : save, child: const Text('保存纪念日')),
      if (pending[kind] != null) Text('待核对 · ${pending[kind]} · 不参与提醒'),
      if (message.isNotEmpty) Text(message),
      if (dates[kind] case final String date) options(date),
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
                Text('${e.value["kind"]}日 · ${e.value["date"]}'),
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
