import 'retention.dart';

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'identity/data/identity_repository.dart';

const categories = ['活动变更', '到期', '交接'];
const alerts = MethodChannel('yangyang/reminders');
const vault = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  ),
);

class ReminderRule {
  bool enabled = false;
  int start = 1320, end = 420;
  bool quiet(int minute) => start <= end
      ? minute >= start && minute < end
      : minute >= start || minute < end;
  bool allows(int minute) => enabled && !quiet(minute);
  bool personal = false, lateDay = false;
  int check = 570, interval = 1440;
  String? window(DateTime now) {
    final minute = now.hour * 60 + now.minute;
    if (!allows(minute)) return null;
    if (!personal) return 'event';
    // Local calendar arithmetic keeps windows stable across DST changes.
    final slot = minute - (minute - check) % interval;
    // Only carry yesterday's check forward if quiet hours crossed midnight.
    if (slot < 0 && !(start > end && slot + 1440 >= start)) return null;
    return DateTime.utc(
      now.year,
      now.month,
      now.day,
      0,
      slot,
    ).toIso8601String();
  }

  List<Object> toJson() => [
    enabled,
    start,
    end,
    personal,
    check,
    interval,
    lateDay,
  ];
  void load(List values) {
    enabled = values[0];
    start = values[1];
    end = values[2];
    if (values.length >= 7) {
      personal = values[3];
      check = values[4];
      interval = values[5];
      lateDay = values[6];
    }
  }
}

String fingerprint(String input) =>
    sha256.convert(utf8.encode(input)).toString();

Future<bool> deliverReminder({
  required Set<String> seen,
  required Set<String> fresh,
  required Future<bool> Function() save,
  required Future<bool> Function() verify,
  required bool Function() allowed,
  required Future<bool> Function() show,
}) async {
  if (fresh.isEmpty || !allowed()) return false;
  seen.addAll(fresh);
  var sent = false;
  try {
    if (await save() && await verify() && allowed()) {
      sent = await show();
    }
    return sent;
  } finally {
    if (!sent) {
      seen.removeAll(fresh);
      await save();
    }
  }
}

class ReminderBell extends StatefulWidget {
  const ReminderBell(this.owner, this.repo, {super.key});
  final String owner;
  final IdentityRepository repo;
  @override
  State<ReminderBell> createState() => _BellState();
}

class _BellState extends State<ReminderBell> with WidgetsBindingObserver {
  final revision = IdentityRepository.sessionRevision.value;
  final rules = List.generate(3, (_) => ReminderRule());
  final counts = <int, int>{};
  final seen = <String>{};
  final titles = <String>[];
  String get key => 'reminders.v1.${widget.owner}';
  VoidCallback? changed;
  Timer? timer;
  bool ready = false, busy = false, failed = false;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  bool get active =>
      valid &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  Future<void> writes = Future.value();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  void clear() {
    timer?.cancel();
    setState(() {
      ready = false;
      counts.clear();
      titles.clear();
    });
    changed?.call();
    alerts.invokeMethod<void>('clear').catchError((Object _) {});
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> load() async {
    try {
      final raw = await vault.read(key: key);
      if (raw != null) {
        final data = jsonDecode(raw);
        for (int i = 0; i < 3; i++) {
          rules[i].load(data['rules'][i]);
        }
        seen.addAll(List<String>.from(data['seen']));
      }
      if (!valid) return;
      setState(() => ready = true);
      timer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
      await refresh();
    } catch (_) {
      if (valid) setState(() => failed = true);
      changed?.call();
    }
  }

  Future<bool> save() async {
    final data = jsonEncode({'rules': rules, 'seen': seen.toList()});
    final ownerKey = key;
    final pending = writes.then((_) => vault.write(key: ownerKey, value: data));
    writes = pending.catchError((Object _) {});
    try {
      await pending;
      return true;
    } catch (_) {
      if (valid) setState(() => failed = true);
      changed?.call();
      return false;
    }
  }

  Future<List<String>> events(int i) async {
    if (i == 1) {
      titles.clear();
      final rows = await todoRows(widget.owner);
      if (!active ||
          await widget.repo.diaryOwner() != widget.owner ||
          !active) {
        titles.clear();
        return [];
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final due = rows
          .where(
            (r) =>
                r.state != 'sent' &&
                r.mine == 0 &&
                r.peer == 0 &&
                r.due > 0 &&
                r.due <= now,
          )
          .toList();
      titles
        ..clear()
        ..addAll(due.map((r) => r.title));
      changed?.call();
      final rule = rules[1];
      if (rule.personal) {
        return [
          for (final r in due)
            if (!rule.lateDay || now - r.due >= 86400000) r.id,
        ];
      }
      final shared = <String>[];
      try {
        final board = await widget.repo.authenticated(
          (api, t) => api.todoBoard(t),
        );
        for (final r in board.items) {
          if ((!r.incoming || r.accepted) &&
              r.senderMs == 0 &&
              r.recipientMs == 0 &&
              r.dueMs > 0 &&
              r.dueMs <= DateTime.now().millisecondsSinceEpoch) {
            shared.add('${r.requestId}:${r.dueMs}');
          }
        }
      } catch (_) {
        // Offline checks only cover personal tasks.
      }
      return [...shared, for (final r in due) '${r.id}:${r.due}'];
    }
    if (i == 0) {
      final board = await widget.repo.authenticated(
        (api, t) => api.todoBoard(t),
      );
      final growth = await widget.repo.authenticated(
        (api, t) => api.myGrowth(t),
      );
      return [
        for (final r in board.items) 'task:${r.requestId}:${r.revision}',
        for (final c in growth.items)
          for (final e in c.entries)
            '${c.family}:${c.child}:${e.activity}:${e.createdAt}',
      ];
    }
    final care = await widget.repo.authenticated((api, t) => api.careGrants(t));
    final transfers = await widget.repo.authenticated(
      (api, t) => api.transfers(t),
    );
    return [
      for (final g in care.items)
        if ((g.status == 'pending' || g.status == 'accepted') &&
            DateTime.now().isBefore(DateTime.parse(g.endsAt)))
          'care:${g.grantId}:${g.status}',
      for (final r in transfers.items)
        if (r.state != 'young' && r.state != 'done')
          '${r.ref.isEmpty ? r.name : r.ref}:${r.state}',
    ];
  }

  Future<void> refresh() async {
    if (!active || !ready || busy) return;
    busy = true;
    try {
      if (await widget.repo.diaryOwner() != widget.owner) {
        if (valid) clear();
        return;
      }
      for (final i in [1, 0, 2]) {
        if (!active) return;
        try {
          final config = jsonEncode(rules[i]);
          final items = await events(i);
          if (config != jsonEncode(rules[i])) continue;
          if (!active) return;
          setState(() => counts[i] = items.length);
          final now = DateTime.now();
          final rule = rules[i];
          final slot = rule.window(now);
          if (slot == null) continue;

          String token(String event) =>
              fingerprint(rule.personal ? 'personal:$slot' : '$i:$event');
          final fresh = items
              .map(token)
              .where((e) => !seen.contains(e))
              .toSet();
          if (fresh.isEmpty ||
              await alerts.invokeMethod<bool>('authorized') != true ||
              !active) {
            continue;
          }
          await deliverReminder(
            seen: seen,
            fresh: fresh,
            save: save,
            verify: () async {
              if (!active ||
                  await widget.repo.diaryOwner() != widget.owner ||
                  !active) {
                return false;
              }
              final current = await events(i);
              return current.any((e) => fresh.contains(token(e))) &&
                  active &&
                  await alerts.invokeMethod<bool>('authorized') == true;
            },
            allowed: () {
              final clock = DateTime.now();
              return active &&
                  !failed &&
                  config == jsonEncode(rule) &&
                  rule.window(clock) == slot;
            },
            show: () async => await alerts.invokeMethod<bool>('show') == true,
          );
        } catch (_) {
          if (valid) setState(() => counts.remove(i));
        }
      }
    } catch (_) {
      if (valid) clear();
    } finally {
      busy = false;
      changed?.call();
    }
  }

  Future<void> open() async {
    refresh();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Settings(this)),
    );
    if (valid) refresh();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '提醒与免打扰',
    onPressed: ready && valid ? open : null,
    icon: Badge(
      isLabelVisible: counts.values.any((n) => n > 0),
      child: const Icon(Icons.notifications_outlined),
    ),
  );
}

class _Settings extends StatefulWidget {
  const _Settings(this.bell);
  final _BellState bell;
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  _BellState get b => widget.bell;
  String status = '未授权时仍可在此查看';
  void changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    b.changed = changed;
  }

  @override
  void dispose() {
    b.changed = null;
    super.dispose();
  }

  Future<void> pick(ReminderRule rule, bool start) async {
    final m = start ? rule.start : rule.end;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60),
    );
    if (time == null || !mounted || !b.valid) return;
    final minutes = time.hour * 60 + time.minute;
    setState(() {
      if (start) {
        rule.start = minutes;
      } else {
        rule.end = minutes;
      }
    });
    await b.save();
  }

  Widget personalSettings(ReminderRule rule) => ExpansionTile(
    title: const Text('本人规则与到期事项'),
    onExpansionChanged: (open) {
      if (open) b.refresh();
    },
    children: [
      SwitchListTile(
        title: const Text('按本人规则提示'),
        subtitle: const Text('沿用到期开关和静默时段。开启后仅提示本机私人待办，每个窗口合并一次。'),
        value: rule.personal,
        onChanged: (v) {
          setState(() => rule.personal = v);
          b.save();
        },
      ),
      if (rule.personal) ...[
        TextButton(
          onPressed: () async {
            final time = await showTimePicker(
              context: context,
              initialTime: TimeOfDay(
                hour: rule.check ~/ 60,
                minute: rule.check % 60,
              ),
            );
            if (time == null || !mounted || !b.valid) return;
            setState(() => rule.check = time.hour * 60 + time.minute);
            await b.save();
          },
          child: Text('检查时间 ${label(rule.check)}'),
        ),
        SwitchListTile(
          title: const Text('仅逾期满 24 小时'),
          subtitle: const Text('关闭时检查全部到期未完成事项'),
          value: rule.lateDay,
          onChanged: (v) {
            setState(() => rule.lateDay = v);
            b.save();
          },
        ),
        SwitchListTile(
          title: const Text('每 6 小时检查一次'),
          subtitle: const Text('关闭时每天一次，回到前台只检查最近一个窗口'),
          value: rule.interval == 360,
          onChanged: (v) {
            setState(() => rule.interval = v ? 360 : 1440);
            b.save();
          },
        ),
      ],
      const Text('本机到期未完成 · 无需联网或通知权限'),
      if (b.titles.isEmpty) const Text('暂无到期事项'),
      for (final title in b.titles) ListTile(title: Text(title)),
    ],
  );
  String label(int m) =>
      '${(m ~/ 60).toString().padLeft(2, "0")}:${(m % 60).toString().padLeft(2, "0")}';
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回首页',
        onPressed: () => Navigator.pop(context),
        icon: const Icon(Icons.arrow_back),
      ),
      title: const Text('提醒与免打扰'),
      actions: [
        IconButton(
          tooltip: '保存期限',
          icon: const Icon(Icons.history),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => RetentionPage(b.widget.owner, b.widget.repo),
            ),
          ),
        ),
      ],
    ),
    body: !b.valid
        ? const Text('请重新登录')
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                '本机前台每分钟检查共享待办变更与成长活动、逾期待办、照护与代管交接。静默结束后再次核对。起止相同表示不静默。',
              ),
              TextButton(
                onPressed: () async {
                  final granted = await alerts.invokeMethod<bool>('request');
                  if (mounted) {
                    setState(
                      () => status = granted == true
                          ? '系统通知已授权'
                          : '请在系统设置中允许通知，应用内仍可查看',
                    );
                  }
                },
                child: const Text('允许系统通知'),
              ),
              Text(status),
              if (b.failed) const Text('设置保存失败，请重新打开核对'),
              for (int i = 0; i < 3; i++)
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: Text(categories[i]),
                        subtitle: Text(
                          b.counts[i] == null
                              ? '待核对'
                              : '应用内 · ${b.counts[i]} 条',
                        ),
                        value: b.rules[i].enabled,
                        onChanged: (v) async {
                          setState(() => b.rules[i].enabled = v);
                          await b.save();
                        },
                      ),
                      Wrap(
                        children: [
                          TextButton(
                            onPressed: () => pick(b.rules[i], true),
                            child: Text('静默开始 ${label(b.rules[i].start)}'),
                          ),
                          TextButton(
                            onPressed: () => pick(b.rules[i], false),
                            child: Text('结束 ${label(b.rules[i].end)}'),
                          ),
                        ],
                      ),
                      if (i == 1) personalSettings(b.rules[i]),
                    ],
                  ),
                ),
            ],
          ),
  );
}
