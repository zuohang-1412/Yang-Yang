import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'identity/data/identity_repository.dart';
import 'card_opening.dart' show openingAmount, yuan;

DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
List<String> cardWarnings(
  int amount,
  int? low,
  DateTime? end,
  int? ahead,
  DateTime now,
) {
  final left = end == null ? null : _day(end).difference(_day(now)).inDays;
  return [
    if (low != null && amount <= low) '余量不足',
    if (left != null && ahead != null && left <= ahead)
      left < 0
          ? '已到期'
          : left == 0
          ? '今天到期'
          : '还有 $left 天到期',
  ];
}

int cardAlarmTime(DateTime? due, DateTime now, bool allowed) =>
    allowed && due != null && due.isAfter(now) ? due.millisecondsSinceEpoch : 0;

class AlertRule {
  const AlertRule(
    this.name,
    this.end,
    this.low,
    this.ahead,
    this.cancelled, {
    this.count = 1,
    this.sent = '',
  });
  final String name, sent;
  final DateTime? end;
  final int? low, ahead;
  final int count;
  final bool cancelled;
  AlertRule cancel(bool value) =>
      AlertRule(name, end, low, ahead, value, count: count);
  AlertRule receipt(String value) =>
      AlertRule(name, end, low, ahead, cancelled, count: count, sent: value);
  List<String> warnings(int amount, DateTime now) =>
      cancelled ? [] : cardWarnings(amount, low, end, ahead, now);
  Map<String, dynamic> toJson() => {
    'name': name,
    'end': end?.toIso8601String(),
    'low': low,
    'ahead': ahead,
    'cancelled': cancelled,
    'count': count,
    'sent': sent,
  };
  factory AlertRule.read(Map<String, dynamic> v) => AlertRule(
    v['name'],
    DateTime.tryParse(v['end'] ?? ''),
    v['low'],
    v['ahead'],
    v['cancelled'],
    count: v['count'],
    sent: v['sent'],
  );
}

class CardAlerts extends StatefulWidget {
  const CardAlerts(this.repo, this.owner, this.cards, {super.key});
  final IdentityRepository repo;
  final String owner;
  final List<CardOpening> cards;
  @override
  State<CardAlerts> createState() => _Alerts();
}

class _Alerts extends State<CardAlerts> {
  static const channel = MethodChannel('yangyang/reminders');
  final revision = IdentityRepository.sessionRevision.value;
  bool get current =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  late final owner = widget.owner;
  late final repo = widget.repo;
  late final key = IdentityRepository.cardAlertKey(owner);
  Map<String, AlertRule> rules = {};
  bool busy = false, loaded = false, editing = false;
  String issue = '';
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
    refresh();
  }

  @override
  void didUpdateWidget(CardAlerts old) {
    super.didUpdateWidget(old);
    if (old.cards != widget.cards) refresh();
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  Future<void> persist() =>
      repo.writeCardAlerts(owner, revision, jsonEncode(rules));
  Future<void> refresh({
    String? id,
    AlertRule? rule,
    bool request = false,
  }) async {
    if (!current || busy || editing) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final raw = await repo.readCardAlerts(owner, revision);
      if (!current) return;
      rules = (jsonDecode(raw ?? '{}') as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, AlertRule.read(v)),
      );
      if (id != null) {
        final saved = Map.of(rules);
        if (rule == null) {
          rules.remove(id);
        } else {
          rules[id] = rule;
        }
        try {
          await persist();
        } catch (_) {
          rules = saved;
          issue = '未能保存提醒，请重试';
          return;
        }
      }
      if (!current) return;
      loaded = true;
      if (rules.isEmpty && !request) return;
      var allowed = await channel.invokeMethod<bool>('authorized') == true;
      if (!current) return;
      if (!allowed && request) {
        allowed = await channel.invokeMethod<bool>('request') == true;
      }
      if (!current) return;
      final pending =
          await channel.invokeMapMethod<String, int>('cardReminders') ?? {};
      final next = <String, String>{};
      var notify = false;
      final now = DateTime.now();
      for (final entry in rules.entries) {
        if (!current) return;
        final r = entry.value;
        final card = widget.cards.where((c) => c.card == entry.key).firstOrNull;
        final active =
            !r.cancelled && (card != null || entry.key.contains(':'));
        final amount = card?.amount ?? r.count;
        final low = active && r.low != null && amount <= r.low!;
        final end = r.end;
        final due = active && end != null && r.ahead != null
            ? DateTime(end.year, end.month, end.day - r.ahead!, 9)
            : null;
        final alarm = sha256
            .convert(utf8.encode('$key/${entry.key}'))
            .toString();
        final target = cardAlarmTime(due, now, allowed);
        final future = target > 0;
        if ((pending[alarm] ?? 0) != target || entry.key == id || !allowed) {
          final ok = await channel.invokeMethod<bool>('setCard', {
            'id': alarm,
            'dueMs': target,
          });
          if (revision != IdentityRepository.sessionRevision.value) {
            await channel.invokeMethod<bool>('setCard', {
              'id': alarm,
              'dueMs': 0,
            });
            return;
          }
          if (ok != true) {
            issue = '系统排程未确认，请重试';
            continue;
          }
        }
        if (!allowed) {
          if (r.sent.contains('scheduled')) {
            next[entry.key] = r.sent.contains('low') ? 'low' : '';
          }
          continue;
        }
        // A scheduled reminder owns this date even after the OS removes it.
        final scheduled = future || due != null && r.sent.contains('scheduled');
        final expired = due != null && !scheduled;
        if (low && !r.sent.contains('low') ||
            expired && !r.sent.contains('due')) {
          notify = true;
        }
        final mark = [
          if (low) 'low',
          if (scheduled) 'scheduled',
          if (expired) 'due',
        ].join('/');
        if (mark != r.sent) next[entry.key] = mark;
      }
      if (!allowed) {
        if (next.isNotEmpty) {
          for (final e in next.entries) {
            rules[e.key] = rules[e.key]!.receipt(e.value);
          }
          await persist();
        }
        issue = '通知未开启，仍可在卡包查看';
        return;
      }
      if (!current || next.isEmpty) return;
      if (notify && await channel.invokeMethod<bool>('show') != true) {
        issue = '通知未送出，请重试';
        return;
      }
      for (final e in next.entries) {
        rules[e.key] = rules[e.key]!.receipt(e.value);
      }
      await persist();
    } catch (_) {
      issue = loaded ? '请重新核对本机设置和通知权限' : '暂时无法读取本机提醒';
    } finally {
      if (current) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  Future<void> edit(String id, [CardOpening? card]) async {
    editing = true;
    final old = rules[id];
    final result = await showDialog<AlertRule>(
      context: context,
      builder: (_) => _Editor(id, card, old, revision),
    );
    editing = false;
    if (current && result != null) await refresh(id: id, rule: result);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = loaded && !busy;
    return PopScope(
      canPop: !busy,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('到期和低余额提醒 · 仅本人本机'),
          const Text('到期按提前日早上 9 点提醒，已过提醒时间立即提示。余量打开卡包时核对。不会联系商家、退订、扣款或记账。'),
          Wrap(
            children: [
              for (final kind in ['优惠券', '免费试用'])
                TextButton(
                  onPressed: enabled
                      ? () => edit('$kind:${const Uuid().v4()}')
                      : null,
                  child: Text('添加$kind'),
                ),
              TextButton(
                onPressed: busy ? null : () => refresh(request: true),
                child: const Text('核对通知权限'),
              ),
            ],
          ),
          if (issue.isNotEmpty) Text(issue),
          for (final c in widget.cards) row(c.card, c),
          for (final id in rules.keys.where((k) => k.contains(':')))
            row(id, null),
        ],
      ),
    );
  }

  Widget row(String id, CardOpening? card) {
    final r = rules[id];
    final trial = id.startsWith('免费试用:');
    final unit = trial ? '次' : '张';
    final amount = card?.amount ?? r!.count;
    final label =
        card?.name ?? '${id.split(':').first} · ${r!.name} · 余 $amount$unit';
    final warnings = r?.warnings(amount, DateTime.now()) ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton(
          key: ValueKey('alert-$id'),
          onPressed: busy || r?.cancelled == true ? null : () => edit(id, card),
          child: Text('$label · 设置提醒'),
        ),
        if (r != null)
          Text(
            r.cancelled
                ? '已标记取消 · 未付款'
                : [
                    if (r.low != null)
                      '余量 ≤ ${card?.unit == "cent" ? yuan(r.low!) : "${r.low} ${card == null ? unit : "次"}"}',
                    if (r.ahead != null)
                      '${r.end!.toIso8601String().split("T").first} 到期 · 提前 ${r.ahead} 天',
                    if (r.low == null && r.ahead == null) '提醒已关闭',
                    ...warnings,
                  ].join(' · '),
          ),
        if (trial && r != null)
          TextButton(
            onPressed: busy
                ? null
                : () => refresh(id: id, rule: r.cancel(!r.cancelled)),
            child: Text(r.cancelled ? '撤销取消' : '标记已取消未付款试用'),
          ),
      ],
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor(this.id, this.card, this.old, this.revision);
  final String id;
  final CardOpening? card;
  final AlertRule? old;
  final int revision;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final old = widget.old;
  late final money = widget.card?.unit == 'cent';
  late final name = TextEditingController(text: old?.name);
  late final count = TextEditingController(text: (old?.count ?? 1).toString());
  late final low = TextEditingController(
    text: old?.low == null
        ? '0'
        : money
        ? yuan(old!.low!).split(' ').first
        : old!.low.toString(),
  );
  late final ahead = TextEditingController(text: (old?.ahead ?? 3).toString());
  late final end = TextEditingController(
    text: old?.end?.toIso8601String().split('T').first,
  );
  late bool balance = old?.low != null, expiry = old?.ahead != null;
  String issue = '';
  @override
  void dispose() {
    for (final c in [name, count, low, ahead, end]) {
      c.dispose();
    }
    super.dispose();
  }

  void save() {
    final old = widget.old;
    final amount = openingAmount(count.text, false);
    final threshold = openingAmount(low.text, money);
    final days = openingAmount(ahead.text, false);
    final date = DateTime.tryParse(end.text);
    if (amount == null ||
        (widget.card == null && name.text.trim().isEmpty) ||
        balance && threshold == null ||
        expiry &&
            (days == null ||
                days > 3650 ||
                date == null ||
                date.toIso8601String().split('T').first != end.text)) {
      setState(() => issue = '请核对名称、非负余量、有效日期和提前天数（0–3650）');
      return;
    }
    final r = AlertRule(
      name.text.trim(),
      date,
      balance ? threshold : null,
      expiry ? days : null,
      false,
      count: amount,
    );
    Navigator.pop(
      context,
      old != null &&
              old.low == r.low &&
              old.end == r.end &&
              old.ahead == r.ahead &&
              old.count == r.count
          ? r.receipt(old.sent)
          : r,
    );
  }

  Widget field(String label, TextEditingController c) => TextField(
    controller: c,
    decoration: InputDecoration(labelText: label),
    maxLength: c == name ? 40 : 12,
  );
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, value, _) {
      if (value != widget.revision) {
        return const AlertDialog(title: Text('账号已切换，请返回'));
      }
      final unit = money
          ? '元'
          : widget.id.startsWith('优惠券:')
          ? '张'
          : '次';
      return AlertDialog(
        title: Text(widget.card?.name ?? widget.id.split(':').first),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.card == null) ...[
              field('名称', name),
              field('剩余（$unit）', count),
            ],
            SwitchListTile(
              title: const Text('低余量提醒'),
              value: balance,
              onChanged: (v) => setState(() => balance = v),
            ),
            if (balance) field('不超过（$unit）', low),
            SwitchListTile(
              title: const Text('到期提醒'),
              value: expiry,
              onChanged: (v) => setState(() => expiry = v),
            ),
            if (expiry) ...[field('到期日 YYYY-MM-DD', end), field('提前天数', ahead)],
            if (issue.isNotEmpty) Text(issue),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('返回'),
          ),
          FilledButton(onPressed: save, child: const Text('保存提醒')),
        ],
      );
    },
  );
}
