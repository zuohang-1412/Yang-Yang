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
  List<Object> toJson() => [enabled, start, end];
  void load(List values) {
    enabled = values[0];
    start = values[1];
    end = values[2];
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
    changed?.call();
    setState(() {
      ready = false;
      counts.clear();
    });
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
    final pending = writes.then((_) => vault.write(key: key, value: data));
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
      final rows = await todoRows(widget.owner);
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
      return [
        ...shared,
        for (final r in rows)
          if (r.state != "sent" &&
              r.mine == 0 &&
              r.peer == 0 &&
              r.due > 0 &&
              r.due <= DateTime.now().millisecondsSinceEpoch)
            '${r.id}:${r.due}',
      ];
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
      if (await widget.repo.diaryOwner() != widget.owner || !active) return;
      for (final i in [1, 0, 2]) {
        if (!active) return;
        try {
          final items = await events(i);
          if (!active) return;
          setState(() => counts[i] = items.length);
          final now = DateTime.now();
          if (!rules[i].allows(now.hour * 60 + now.minute)) continue;
          final fresh = items
              .map((e) => fingerprint('$i:$e'))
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
              return current.any((e) => fresh.contains(fingerprint('$i:$e'))) &&
                  active &&
                  await alerts.invokeMethod<bool>('authorized') == true;
            },
            allowed: () {
              final clock = DateTime.now();
              return active && rules[i].allows(clock.hour * 60 + clock.minute);
            },
            show: () async => await alerts.invokeMethod<bool>('show') == true,
          );
        } catch (_) {
          if (valid) setState(() => counts.remove(i));
        }
      }
    } catch (_) {
      if (valid) setState(counts.clear);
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
    onPressed: ready ? open : null,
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
                    ],
                  ),
                ),
            ],
          ),
  );
}
