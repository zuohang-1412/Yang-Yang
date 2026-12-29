import 'dart:async';

import 'subscription_calendar.dart';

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
    this.plan,
  });
  final String name, sent;
  final Subscription? plan;
  AlertRule withPlan(Subscription p) =>
      AlertRule(name, null, null, null, cancelled, plan: p);
  final DateTime? end;
  final int? low, ahead;
  final int count;
  final bool cancelled;
  AlertRule cancel(bool value) =>
      AlertRule(name, end, low, ahead, value, count: count, plan: plan);
  AlertRule receipt(String value) => AlertRule(
    name,
    end,
    low,
    ahead,
    cancelled,
    count: count,
    sent: value,
    plan: plan,
  );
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
    if (plan != null) 'plan': plan,
  };
  factory AlertRule.read(Map<String, dynamic> v) => AlertRule(
    v['name'],
    DateTime.tryParse(v['end'] ?? ''),
    v['low'],
    v['ahead'],
    v['cancelled'],
    count: v['count'],
    sent: v['sent'],
    plan: v['plan'] == null ? null : Subscription.read(v['plan']),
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

  String? snapshot;
  Future<void> persist() async {
    final next = jsonEncode(rules);
    await repo.writeCardAlerts(owner, revision, next, expected: snapshot);
    snapshot = next;
  }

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
      final conflict = id != null && snapshot != raw;
      snapshot = raw;
      rules = (jsonDecode(raw ?? '{}') as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, AlertRule.read(v)),
      );
      if (conflict) {
        receipts = {};
        issue = '卡包已更新，请重新核对';
        return;
      }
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
      receipts = {};
      if (rules.values.any((r) => r.plan?.payments.isNotEmpty == true)) {
        try {
          final data = await repo.authenticatedOwner(
            owner,
            (a, t) => a.expenseBooks(t),
          );
          if (!current) return;
          receipts = {for (final e in eligible(data)) e.operation: e};
        } catch (_) {
          if (!current) return;
          // Unverified links never count. Local notification scheduling still works.
        }
      }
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
        final due = active && r.plan != null
            ? r.plan!.next(now)
            : active && end != null && r.ahead != null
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

  String day(DateTime d) => d.toIso8601String().split('T').first;
  Future<void> editPlan(String id) async {
    editing = true;
    final old = rules[id];
    final plan = old?.plan;
    var account = plan?.account ?? '',
        name = old?.name ?? '',
        amount = plan == null ? '' : yuan(plan.cents).split(' ').first,
        date = plan == null ? '' : day(plan.anchor),
        used = plan?.used == null ? '' : day(plan!.used!);
    var annual = plan?.months != 1;
    String error = '';
    DateTime? parse(String value) {
      final d = DateTime.tryParse(value);
      return d != null && d.year >= 1900 && d.year <= 9998 && day(d) == value
          ? d
          : null;
    }

    final result = await showDialog<AlertRule>(
      context: context,
      builder: (ctx) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (ctx, v, _) {
          if (v != revision) return const AlertDialog(title: Text('账号已切换，请返回'));
          return StatefulBuilder(
            builder: (ctx, update) {
              Widget input(
                String label,
                String initial,
                ValueChanged<String> change,
              ) => TextFormField(
                initialValue: initial,
                onChanged: change,
                maxLength: 40,
                decoration: InputDecoration(labelText: label),
              );
              return AlertDialog(
                title: const Text('外部订阅'),
                scrollable: true,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    input('订阅名称', name, (s) => name = s),
                    input('账户代号（选填，勿填真实账号）', account, (s) => account = s),
                    SwitchListTile(
                      title: Text(annual ? '按年' : '按月'),
                      value: annual,
                      onChanged: (b) => update(() => annual = b),
                    ),
                    input('每期金额（元）', amount, (s) => amount = s),
                    input('计划起算日 YYYY-MM-DD', date, (s) => date = s),
                    input('最近使用 YYYY-MM-DD（选填）', used, (s) => used = s),
                    if (error.isNotEmpty) Text(error),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('返回'),
                  ),
                  TextButton(
                    onPressed: () {
                      final cents = openingAmount(amount, true),
                          anchor = parse(date),
                          last = parse(used);
                      if (name.trim().isEmpty ||
                          cents == null ||
                          cents <= 0 ||
                          anchor == null ||
                          used.isNotEmpty &&
                              (last == null || last.isAfter(DateTime.now()))) {
                        update(() => error = '请核对名称、正金额和日期，最近使用不能晚于今天');
                        return;
                      }
                      if (name.contains('#') ||
                          account.contains('#') ||
                          name.trim().runes.length +
                                  account.trim().runes.length >
                              (account.trim().isEmpty ? 40 : 39)) {
                        update(() => error = '名称限 40 字，带代号合计限 39 字，不含 #');
                        return;
                      }
                      if (rules.entries.any(
                        (x) =>
                            x.key != id &&
                            x.value.plan?.reference(x.value.name) ==
                                (account.trim().isEmpty
                                    ? name.trim()
                                    : '${name.trim()}#${account.trim()}'),
                      )) {
                        update(() => error = '同名订阅请使用不同账户代号');
                        return;
                      }
                      final months = annual ? 12 : 1;
                      if (plan != null &&
                          plan.payments.isNotEmpty &&
                          (old!.name != name.trim() ||
                              plan.account != account.trim() ||
                              plan.months != months ||
                              plan.anchor != anchor)) {
                        update(() => error = '变更服务、账户或周期前请先解除付款标记');
                        return;
                      }
                      final p = Subscription(
                        anchor,
                        cents,
                        months,
                        used: last,
                        skipped:
                            anchor == plan?.anchor && months == plan?.months
                            ? plan?.skipped
                            : null,
                        account: account.trim(),
                        periods: plan?.periods ?? {},
                        originals: plan?.originals ?? {},
                        payments: plan?.payments ?? {},
                      );
                      Navigator.pop(
                        ctx,
                        AlertRule(
                          name.trim(),
                          null,
                          null,
                          null,
                          old?.cancelled ?? false,
                          plan: p,
                        ),
                      );
                    },
                    child: const Text('保存订阅'),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
    editing = false;
    if (current && result != null) {
      await refresh(id: id, rule: result, request: old == null);
    }
  }

  List<ExpenseInput> eligible(ExpenseBooks data) => [
    for (final b in data.books.where((b) => b.active))
      for (final e in b.entries)
        if (e.author == b.owner &&
            e.month > 0 &&
            e.ownPaid == e.cents &&
            !b.refunds.any(
              (x) =>
                  x.originalAuthor == b.owner &&
                  x.originalOperation == e.operation,
            ) &&
            !b.reviews.any(
              (x) =>
                  x.same &&
                  (x.author == b.owner ? x.mine : x.peer) == e.operation,
            ))
          e,
  ];
  DateTime month = DateTime.now();
  Map<String, ExpenseInput> receipts = {};
  Subscription verifiedPlan(Subscription p) {
    var result = p;
    for (final entry in p.payments.entries) {
      final e = receipts[entry.key];
      if (e == null ||
          e.month != entry.value.first ||
          e.cents != entry.value.last) {
        result = result.confirm(entry.key, 0, 0);
      }
    }
    return result;
  }

  Widget monthly() {
    final plans = rules.values.where((r) => r.plan != null).toList();
    final period = month.year * 100 + month.month;
    final events = <({int day, String name, int amount})>[];
    int average = 0, paid = 0, total = 0;
    bool uncertain = false;
    final payments = <Widget>[];
    for (final r in plans) {
      final p = r.plan!, checked = verifiedPlan(p);
      final date = p.inMonth(month);
      if (date != null) {
        total += p.cents;
        events.add((day: date.day, name: p.reference(r.name), amount: p.cents));
      }
      if (period >= p.anchor.year * 100 + p.anchor.month) average += p.average;
      if (p.payments.length != checked.payments.length) uncertain = true;
      final amount = checked.paid(period);
      paid += amount;
      if (amount > 0) {
        payments.add(Text('${p.reference(r.name)} · 已核对 ${yuan(amount)}'));
      }
    }
    events.sort((a, b) => a.day.compareTo(b.day));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: month.year > 1900 || month.month > 1
                  ? () => setState(
                      () => month = DateTime(month.year, month.month - 1),
                    )
                  : null,
              child: const Text('上月'),
            ),
            Text('${month.year} 年 ${month.month} 月'),
            TextButton(
              onPressed: month.year < 9999 || month.month < 12
                  ? () => setState(
                      () => month = DateTime(month.year, month.month + 1),
                    )
                  : null,
              child: const Text('下月'),
            ),
          ],
        ),
        Text('月均参考 ${yuan(average)} · 计划合计 ${yuan(total)}'),
        if (events.isEmpty) const Text('本月无计划'),
        for (final e in events)
          Text('${e.day} 日 · ${e.name} · 计划 ${yuan(e.amount)}（不计支出）'),
        Text('本月已核对实付 ${yuan(paid)}'),
        ...payments,
        if (uncertain) const Text('部分付款无法核实，已排除。请检查网络、账本权限或退款。'),
      ],
    );
  }

  Future<String?> confirmRenewal(
    BuildContext context,
    ExpenseInput e,
    int period,
    Subscription plan,
  ) {
    String code = 'CNY', amount = '', error = '';
    return showDialog<String>(
      context: context,
      builder: (ctx) => ValueListenableBuilder(
        valueListenable: IdentityRepository.sessionRevision,
        builder: (ctx, v, _) {
          if (v != revision) return const AlertDialog(title: Text('账号已切换，请返回'));
          return StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              scrollable: true,
              title: const Text('确认续费实付'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${e.label} · 账期 $period'),
                  Text(
                    '预估 ${yuan(plan.cents)} · ${e.month} 实付 ${yuan(e.cents)}',
                  ),
                  const Text('仅在本机标记已有付款，不新增支出。外币请照原单填写，不换算。'),
                  DropdownButton<String>(
                    value: code,
                    items: [
                      for (final c in currencyDigits.keys)
                        DropdownMenuItem(value: c, child: Text(c)),
                    ],
                    onChanged: (c) => update(() {
                      code = c!;
                      amount = '';
                      error = '';
                    }),
                  ),
                  if (code != 'CNY')
                    TextField(
                      key: ValueKey(code),
                      decoration: const InputDecoration(labelText: '原币金额'),
                      onChanged: (v) => amount = v,
                    ),
                  if (error.isNotEmpty) Text(error),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('取消核对'),
                ),
                TextButton(
                  onPressed: () {
                    final value = code == 'CNY'
                        ? 'CNY ${yuan(e.cents).split(' ').first}'
                        : originalAmount(code, amount);
                    if (value == null) {
                      update(
                        () => error = '请输入正数，最多 ${currencyDigits[code]} 位小数',
                      );
                      return;
                    }
                    Navigator.pop(ctx, value);
                  },
                  child: const Text('确认已有实付'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> review(String id) async {
    if (!current || busy || editing) return;
    setState(() => editing = true);
    final r = rules[id]!, p = r.plan!;
    try {
      final data = await repo.authenticatedOwner(
        owner,
        (a, t) => a.expenseBooks(t),
      );
      if (!current) return;
      final entries = eligible(data);
      setState(() => receipts = {for (final e in entries) e.operation: e});
      int billing(ExpenseInput e) => p.billingMonth(r.name, e.label, e.month);
      final rows = [
        for (final e in entries)
          if (p.matches(r.name, e.label, e.month) &&
              !p.taken(billing(e)) &&
              !rules.entries.any(
                (x) =>
                    x.key != id &&
                    x.value.plan?.conflicts(
                          x.value.name,
                          e.label,
                          e.month,
                          e.operation,
                        ) ==
                        true,
              ))
            e,
      ];
      bool recurring(ExpenseInput e) => rows.any(
        (x) =>
            x.cents == e.cents &&
            x.label == e.label &&
            x.relation == e.relation &&
            ((x.month ~/ 100 - e.month ~/ 100) * 12 +
                        x.month % 100 -
                        e.month % 100)
                    .abs() ==
                p.months,
      );
      if (!mounted || !current) return;
      final result = await showDialog<Subscription>(
        context: context,
        builder: (ctx) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (ctx, v, _) {
            if (v != revision) {
              return const AlertDialog(title: Text('账号已切换，请返回'));
            }
            return SimpleDialog(
              title: const Text('核对本人已有付款'),
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    '只关联本人全付流水，不改账本。消费名称须与订阅名称一致，有账户时追加 #代号。默认按付款月核对，跨月追加 ##YYYYMM 指定账期。共享账本勿写真实账号。',
                  ),
                ),
                for (final k in p.payments.keys)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx, p.confirm(k, 0, 0)),
                    child: Text(
                      '解除标记 · 账期 ${p.periodOf(k)} · 付款月 ${p.payments[k]!.first} · ${k.substring(30)}',
                    ),
                  ),
                for (final e in rows.where(
                  (x) => !p.payments.containsKey(x.operation),
                ))
                  SimpleDialogOption(
                    onPressed: () async {
                      final original = await confirmRenewal(
                        ctx,
                        e,
                        billing(e),
                        p,
                      );
                      if (original != null && ctx.mounted && current) {
                        Navigator.pop(
                          ctx,
                          p.confirm(
                            e.operation,
                            e.month,
                            e.cents,
                            period: billing(e),
                            original: original,
                          ),
                        );
                      }
                    },
                    child: Text(
                      '${recurring(e) ? "疑似固定账单 · " : ""}${e.label} · ${e.month} · ${yuan(e.cents)} · 尾号 ${e.operation.substring(30)}',
                    ),
                  ),
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('暂不关联'),
                ),
              ],
            );
          },
        ),
      );
      editing = false;
      if (current && result != null) {
        await refresh(id: id, rule: r.withPlan(result));
      }
    } catch (_) {
      if (current) {
        setState(() {
          receipts = {};
          issue = '请联网后重新核对付款';
        });
      }
    } finally {
      if (current) setState(() => editing = false);
    }
  }

  Widget calendar(String id, bool enabled) {
    final r = rules[id]!, p = r.plan!, now = DateTime.now();
    final paused = p.skipped?.isAfter(now) == true;
    final checked = verifiedPlan(p);
    final months = checked.payments.values.map((x) => x.first).toSet().toList()
      ..sort();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${p.reference(r.name)} · ${p.months == 12 ? "年费" : "月费"} ${yuan(p.cents)} · 月均 ${yuan(p.average)}',
            ),
            Text('计划 ${day(p.due(now))}、${day(p.due(p.due(now)))}'),
            Text(
              r.cancelled
                  ? '本机提醒已关闭'
                  : '${paused ? "下一期已暂停 · " : ""}提醒 ${day(p.next(now))} 09:00',
            ),
            Text(
              '最近使用 ${p.used == null ? "未知" : day(p.used!)}${p.idle(now) ? " · 满 90 天，可能闲置，请本人核对" : ""}',
            ),
            if (p.payments.isEmpty) const Text('未关联付款 · 实付 0.00 元'),
            for (final k in checked.originals.keys)
              Text(
                '账期 ${checked.periodOf(k)} · 原币 ${checked.originals[k]} · ${checked.payments[k]!.first} 结算 ${yuan(checked.payments[k]!.last)}',
              ),
            for (final m in months) Text('$m 已核对实付 ${yuan(checked.paid(m))}'),
            Wrap(
              children: [
                TextButton(
                  onPressed: enabled ? () => editPlan(id) : null,
                  child: const Text('编辑订阅'),
                ),
                TextButton(
                  onPressed: enabled ? () => review(id) : null,
                  child: const Text('核对已有付款'),
                ),
                if (!r.cancelled)
                  TextButton(
                    onPressed: enabled
                        ? () => refresh(
                            id: id,
                            rule: r.withPlan(
                              paused ? p.resume() : p.pause(now),
                            ),
                          )
                        : null,
                    child: Text(paused ? '恢复下一期' : '暂停下一期提醒'),
                  ),
                TextButton(
                  onPressed: enabled
                      ? () => refresh(id: id, rule: r.cancel(!r.cancelled))
                      : null,
                  child: Text(r.cancelled ? '开启订阅提醒' : '关闭订阅提醒'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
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
    final enabled = loaded && !busy && !editing;
    return PopScope(
      canPop: !busy && !editing,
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
                onPressed: busy || editing
                    ? null
                    : () => refresh(request: true),
                child: const Text('核对通知权限'),
              ),
            ],
          ),
          if (issue.isNotEmpty) Text(issue),
          for (final c in widget.cards) row(c.card, c),
          for (final id in rules.keys.where(
            (k) => k.contains(':') && rules[k]!.plan == null,
          ))
            row(id, null),
          const Divider(),
          const Text('外部订阅日历 · 仅本人本机'),
          const Text(
            '计划从起算日开始，历史付款按账本月份单列。月均和计划不计支出。打开卡包更新下一次排程，暂停只跳过一期。不会向商家续费或退订。',
          ),
          TextButton(
            onPressed: enabled
                ? () => editPlan('订阅:${const Uuid().v4()}')
                : null,
            child: const Text('添加订阅'),
          ),
          if (rules.values.any((r) => r.plan != null)) monthly(),
          for (final id in rules.keys.where((k) => rules[k]!.plan != null))
            calendar(id, enabled),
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
