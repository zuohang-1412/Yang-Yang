import 'repeat_page.dart';
import 'appointment_alert.dart';
import "parent_assistance.dart";
import 'service_exit.dart';
import 'capacity.dart';

import 'package:flutter/foundation.dart' show listEquals;

import 'dart:typed_data' show BytesBuilder;

import 'migration.dart';
import 'originals.dart';
import 'nas_store.dart';

import 'dart:ui' as ui;

import 'backup_button.dart';
import 'restore_button.dart';
import 'backup_manifest.dart';
import 'backup_copy.dart' show MissingOriginals, BackupPlan;
import 'offline_record.dart' show decodePhoto;

import 'envelope.dart';
import 'diary.dart'
    show
        videoCover,
        letterRepository,
        lettersDue,
        letterChanges,
        letterClock,
        Diary,
        DiaryView;

import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;

import "conditional.dart";
import 'birthday_rule.dart';
import 'anniversary.dart';
import 'task_week.dart' show pickRecordTime;

import 'dart:io';

import '../api/client.g.dart'
    show QuotaSample, QuotaUpload, Usage, MigrationRequest, MigrationView;
import 'family_space.dart';
import 'backup_scope.dart';
import '../api/client.g.dart' show LifeBoard, BackupInfo;
import 'retention.dart';

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';
import 'calendar.dart';
import '../api/client.g.dart' show CalendarSearch;
import 'identity/data/identity_repository.dart';

import '../api/transport.dart' show ApiFailure, Transport;
import '../api/client.g.dart' show ApiClient;
import 'backup_copy.dart'
    show transferArchive, ResumeFile, recoveryCode, ArchiveTooLarge;

part 'conditional_page.dart';
part 'daily_backup.dart';
part 'daily_controls.dart';
part 'nas_controls.dart';
part 'migration_controls.dart';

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

// Only an opaque, per-owner key and the due time cross into UserNotifications.
String todoReminderKey(String owner, String id) =>
    fingerprint(jsonEncode([owner, id]));

// The home bell also needs delivered notifications to suppress duplicates.
// Only pending requests can confirm that a future alert is scheduled.
Future<Map<String, int>> todoReminders({bool pendingOnly = false}) async {
  if (defaultTargetPlatform != TargetPlatform.iOS) return {};
  try {
    return await alerts.invokeMapMethod<String, int>(
          pendingOnly ? 'pendingTodoReminders' : 'todoReminders',
        ) ??
        {};
  } on PlatformException {
    return {};
  } on MissingPluginException {
    return {};
  }
}

Future<bool> _setTodo(String id, int due) async {
  try {
    return await alerts.invokeMethod<bool>('setTodo', {
          'id': id,
          'dueMs': due,
        }) ==
        true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<void> cancelTodoReminder(String owner, String id) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    await _setTodo(todoReminderKey(owner, id), 0);
  }
}

// Keep listening while the account page (and thus the sign-out button) is
// visible. The home page and its bell are disposed when entering that page.
bool _watchingSession = false;
void _watchTodoSession() {
  if (_watchingSession || defaultTargetPlatform != TargetPlatform.iOS) return;
  _watchingSession = true;
  IdentityRepository.sessionRevision.addListener(() {
    unawaited(
      alerts.invokeMethod<void>('clearTodos').catchError((Object _) {}),
    );
  });
}

const todoPermissionIssue = '待办已保存。请在系统设置中允许秧秧通知，再开启提醒';
const _expiredTodo = '待办已保存，提醒时间已过，请重新设定到期时间';
const _missingTodo = '待办已保存，未能设置本机提醒，请重新设定到期时间';

Future<String?> todoNotificationWarning() async {
  try {
    final settings = await alerts.invokeMapMethod<String, bool>(
      'notificationSettings',
    );
    if (settings == null) return '无法读取通知设置，请检查锁屏提醒权限';
    if (settings['authorized'] != true) return '请在系统设置中允许秧秧通知';
    final missing = [
      if (settings['lockScreen'] != true) '锁定屏幕',
      if (settings['notificationCenter'] != true) '通知中心',
    ];
    final issues = [
      if (missing.isNotEmpty) '请在通知设置中勾选「${missing.join('」和「')}」',
      if (settings['scheduledDelivery'] == true) '定时摘要可能延迟提醒，建议改为立即推送',
    ];
    return issues.isEmpty ? null : issues.join('。');
  } on PlatformException {
    return '无法读取通知设置，请检查锁屏提醒权限';
  } on MissingPluginException {
    return '无法读取通知设置，请检查锁屏提醒权限';
  }
}

Future<bool> openNotificationSettings() async {
  try {
    return await alerts.invokeMethod<bool>('openNotificationSettings') == true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<String?> scheduleTodoReminder(
  String owner,
  String id,
  int due, {
  required Future<bool> Function() verify,
  DateTime Function() clock = DateTime.now,
  bool requestPermission = true,
}) async {
  _watchTodoSession();
  final revision = IdentityRepository.sessionRevision.value;
  final key = todoReminderKey(owner, id);
  bool isFuture() => due > clock().millisecondsSinceEpoch;
  bool sameSession() => revision == IdentityRepository.sessionRevision.value;
  Future<String> cancel(String issue) async {
    await cancelTodoReminder(owner, id);
    return issue;
  }

  if (!isFuture()) return cancel(_expiredTodo);
  try {
    if (!await verify() || !sameSession()) return _missingTodo;
    var allowed = await alerts.invokeMethod<bool>('authorized') == true;
    if (!allowed && requestPermission && await verify() && sameSession()) {
      allowed = await alerts.invokeMethod<bool>('request') == true;
    }
    if (!sameSession()) return _missingTodo;
    if (!allowed) return await cancel(todoPermissionIssue);
    if (!await verify() || !sameSession()) return _missingTodo;
    if (!isFuture()) return await cancel(_expiredTodo);
    if (await _setTodo(key, due)) {
      final pending = await todoReminders(pendingOnly: true);
      if (!sameSession()) return await cancel(_missingTodo);
      if (pending[key] == due) return null;
    }
    return isFuture() ? _missingTodo : _expiredTodo;
  } catch (_) {
    return cancel(_missingTodo);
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
  final notifiedTodos = <String>{};
  String get key => 'reminders.v1.${widget.owner}';
  VoidCallback? changed;
  Timer? repeatTimer;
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
    _watchTodoSession();
    unawaited(AppointmentAlert.restore(widget.owner, widget.repo));
    watchAnniversarySession();
    letterChanges.addListener(checkLetters);
    envelopeChanges.addListener(checkEnvelopes);
    IdentityRepository.receiptScope.addListener(hideEnvelopes);
    load();
  }

  void clear() {
    hideEnvelopes();
    repeatTimer?.cancel();
    timer?.cancel();
    setState(() {
      generation++;
      controls++;
      pendingDrafts.clear();
      enabledDrafts.clear();
      history.clear();
      ends.clear();
      ready = false;
      counts.clear();
      titles.clear();
    });
    changed?.call();
    alerts.invokeMethod<void>('clear').catchError((Object _) {});
  }

  @override
  void dispose() {
    letterChanges.removeListener(checkLetters);
    envelopeChanges.removeListener(checkEnvelopes);
    IdentityRepository.receiptScope.removeListener(hideEnvelopes);
    repeatTimer?.cancel();
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      hideEnvelopes();
      checkId++;
      setState(() => hasLetter = false);
      generation++;
      pendingDrafts.clear();
    } else {
      refresh();
    }
  }

  String? grant;
  Future<void> load() async {
    try {
      final session = await vault.read(key: IdentityRepository.sessionKey);
      grant = session == null ? null : fingerprint(session);
      final raw = await vault.read(key: key);
      if (raw != null) {
        final data = jsonDecode(raw);
        for (int i = 0; i < 3; i++) {
          rules[i].load(data['rules'][i]);
        }
        seen.addAll(List<String>.from(data['seen']));
        ends.addAll(Map<String, String>.from(data['ends'] ?? {}));
        history.addAll(List<String>.from(data['history'] ?? []));
        enabledDrafts.addAll(List<int>.from(data['conditions'] ?? []));
        for (final i in enabledDrafts) {
          ends.putIfAbsent('$i', () => '99991231');
        }
        acknowledged.addAll(Map<String, String>.from(data['checked'] ?? {}));
        if (data['grant'] != null && data['grant'] != grant) {
          for (final i in enabledDrafts) {
            cancelWindow(i);
            logRule(i, '跳过 · 会话授权已失效');
          }
          enabledDrafts.clear();
          await automationStatus(widget.owner, verifyOwner, action: '失权');
          if (!valid || !await save()) return;
        }
      }
      if (!valid) return;
      if (grant != null && (raw == null || jsonDecode(raw)['grant'] == null)) {
        if (!await save() || !valid) return;
      }
      setState(() => ready = true);
      repeatTimer = Timer.periodic(
        const Duration(seconds: 20),
        (_) => checkRepeats(),
      );
      unawaited(checkRepeats());
      timer = Timer.periodic(const Duration(minutes: 1), (_) => refresh());
      await refresh();
    } catch (_) {
      if (valid) setState(() => failed = true);
      changed?.call();
    }
  }

  Future<bool> save() async {
    final data = jsonEncode({
      'rules': rules,
      'seen': seen.toList(),
      'grant': grant,
      'ends': ends,
      'history': history,
      'conditions': enabledDrafts.toList(),
      'checked': acknowledged,
    });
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

  // Independent of diary migrations and the duration of the regular poll.
  bool checkingRepeats = false;
  Future<void> checkRepeats() async {
    final rule = rules[1];
    final ticket = controls;
    bool allowed() {
      final now = DateTime.now();
      return active &&
          ready &&
          !failed &&
          controls == ticket &&
          !rule.personal &&
          rule.allows(now.hour * 60 + now.minute);
    }

    if (checkingRepeats || !allowed()) return;
    checkingRepeats = true;
    try {
      Future<Set<String>> tokens() async => (await repeatSignals(
        widget.repo,
        widget.owner,
      )).map((e) => fingerprint('1:$e')).toSet();
      final fresh = (await tokens()).difference(seen);
      if (fresh.isEmpty ||
          !allowed() ||
          await alerts.invokeMethod<bool>('authorized') != true) {
        return;
      }
      await deliverReminder(
        seen: seen,
        fresh: fresh,
        save: save,
        allowed: allowed,
        verify: () async =>
            allowed() &&
            (await tokens()).containsAll(fresh) &&
            await alerts.invokeMethod<bool>('authorized') == true,
        show: () async => await alerts.invokeMethod<bool>('show') == true,
      );
    } catch (_) {
      // Recheck before expiry. Never replay missed minutes.
    } finally {
      checkingRepeats = false;
    }
  }

  Future<List<String>> schedules(int i) async {
    try {
      final data = await widget.repo.authenticated(
        (api, t) => api.readCalendar(const CalendarSearch(query: ''), t),
      );
      return calendarSignals(data, DateTime.now().millisecondsSinceEpoch, i);
    } catch (_) {
      return [];
    }
  }

  Future<List<String>> events(int i) async {
    if (i == 1) {
      titles.clear();
      final rows = await todoRows(widget.owner);
      final blocked = await stoppedTasks(widget.owner);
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
                !blocked.contains(r.id) &&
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
      // Preserve overdue badges and explicit periodic summaries. A one-time
      // alert already delivered by iOS must not trigger a second bell alert.
      final notifications = await todoReminders();
      bool scheduled(String id, int due) =>
          notifications[todoReminderKey(widget.owner, id)] == due;
      notifiedTodos
        ..clear()
        ..addAll([
          for (final r in due)
            if (scheduled(r.id, r.due)) '${r.id}:${r.due}',
        ]);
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
            final event = '${r.requestId}:${r.dueMs}';
            shared.add(event);
            if (!r.incoming && scheduled(r.todo, r.dueMs)) {
              notifiedTodos.add(event);
            }
          }
        }
      } catch (_) {
        // Offline checks only cover personal tasks.
      }
      return [
        ...await schedules(i),
        ...shared,
        for (final r in due) '${r.id}:${r.due}',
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
        ...await schedules(i),
        for (final r in board.items) 'task:${r.requestId}:${r.revision}',
        for (final c in growth.items)
          for (final e in c.entries)
            if (!e.incoming && e.fact.isEmpty)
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

  Future<bool> verifyDates(
    Set<String> fresh,
    Future<Set<String>> Function() tokens,
  ) async {
    await checkArchive(widget.repo, widget.owner);
    return await verifyOwner() && (await tokens()).containsAll(fresh);
  }

  Future<void> checkAnniversaries() async {
    await checkArchive(widget.repo, widget.owner);
    if (usesAnniversaryAlerts && active) {
      await syncAnniversaryAlerts(widget.owner, verify: verifyOwner);
    }
    final rule = rules[1];
    bool allowed() {
      final now = DateTime.now();
      return active && !failed && rule.allows(now.hour * 60 + now.minute);
    }

    if (!allowed()) return;
    Future<Set<String>> tokens() async => (await dueAnniversaries(
      widget.owner,
      DateTime.now(),
    )).map(fingerprint).toSet();
    final fresh = (await tokens()).difference(seen);
    if (fresh.isEmpty ||
        !allowed() ||
        await alerts.invokeMethod<bool>('authorized') != true) {
      return;
    }
    await deliverReminder(
      seen: seen,
      fresh: fresh,
      save: save,
      verify: () async =>
          allowed() &&
          await widget.repo.diaryOwner() == widget.owner &&
          await alerts.invokeMethod<bool>('authorized') == true &&
          await verifyDates(fresh, tokens),
      allowed: allowed,
      show: () async => await alerts.invokeMethod<bool>('showDate') == true,
    );
  }

  Future<bool> verifyOwner() async =>
      active && await widget.repo.diaryOwner() == widget.owner && active;

  final ends = <String, String>{};
  final history = <String>[];
  bool expired(int i) => !inTerm(draftClock(), ends['$i'] ?? '99991231');
  void logRule(int i, String result) {
    final line =
        "${draftClock().toString().substring(0, 16)} ${['早晨', '月底', '空间'][i]} · $result";
    if (history
        .take(3)
        .any(
          (e) =>
              e.substring(0, 10) == line.substring(0, 10) &&
              e.substring(16) == line.substring(16),
        )) {
      return;
    }
    history.insert(0, line);
    if (history.length > 100) history.removeLast();
  }

  void cancelWindow(int i) {
    final token =
        pendingDrafts.remove(i) ??
        (i == 2 ? 'low' : conditionKey(i, draftClock()));
    if (token != null) acknowledged['$i'] = token;
  }

  int controls = 0;
  final enabledDrafts = <int>{};
  final acknowledged = <String, String>{};
  final pendingDrafts = <int, String>{};
  final signals = ValueNotifier<int>(0);
  int generation = 0;
  Future<void> pollDrafts() async {
    final serial = ++generation;
    final next = <int, String>{};
    final previous = history.firstOrNull;
    bool current() => serial == generation && active && ready;
    try {
      if (!await verifyOwner() || !current()) return;
      for (final key in ends.keys) {
        final i = int.parse(key);
        if (!enabledDrafts.contains(i) &&
            windowWarning(i, draftClock()) == null) {
          logRule(i, '跳过 · 已暂停');
        }
      }

      for (final i in enabledDrafts.toList()) {
        if (!current()) return;
        if (expired(i)) {
          logRule(i, '跳过 · 授权到期');
          continue;
        }
        Usage? q;
        if (i == 2) {
          try {
            q = await widget.repo.authenticated((a, t) => a.quotaUsage(t));
          } catch (_) {
            if (current()) logRule(i, "跳过 · 无法核实用量或权限");
            continue;
          }
          if (!current()) return;
          if (q == null || q.owner != widget.owner || expired(i)) {
            logRule(i, "跳过 · 授权无效");
            continue;
          }
          if (q.limitBytes <= 0 || q.usedBytes < 0) {
            logRule(i, '跳过 · 容量数据不足');
            continue;
          }
          if (q.limitBytes > 0 &&
              q.usedBytes >= 0 &&
              q.usedBytes * 10 <= q.limitBytes * 9 &&
              acknowledged.remove('2') != null) {
            await save();
            if (!current()) return;
          }
        }
        final token = conditionKey(
          i,
          draftClock(),
          used: q?.usedBytes,
          limit: q?.limitBytes,
        );
        logRule(
          i,
          token == null
              ? '跳过 · 条件未满足'
              : acknowledged['$i'] == token
              ? '跳过 · 已核对'
              : '待确认',
        );
        if (token != null && acknowledged['$i'] != token) next[i] = token;
      }
      if (!await verifyOwner()) next.clear();
    } catch (_) {
      next.clear();
    } finally {
      if (current()) {
        next.removeWhere(
          (i, key) =>
              expired(i) ||
              acknowledged['$i'] == key ||
              windowWarning(i, draftClock()) != null,
        );
        setState(() {
          pendingDrafts
            ..clear()
            ..addAll(next);
        });
        if (previous != history.firstOrNull) unawaited(save());
        signals.value++;
        changed?.call();
      }
    }
  }

  int checkId = 0;
  bool hasEnvelope = false;
  int envelopeTicket = 0;
  void hideEnvelopes() {
    envelopeTicket++;
    if (hasEnvelope) {
      setState(() => hasEnvelope = false);
      changed?.call();
    }
  }

  Future<void> checkEnvelopes() async {
    hideEnvelopes();
    if (!active) return;
    final id = envelopeTicket, owner = widget.owner;
    try {
      if (await envelopesDue(widget.repo, owner) &&
          active &&
          envelopeTicket == id &&
          widget.owner == owner) {
        setState(() => hasEnvelope = true);
        changed?.call();
      }
    } catch (_) {
      return;
    }
  }

  bool hasLetter = false;
  Future<void> checkLetters() async {
    if (!active) return;
    final ticket = ++checkId;
    final owner = widget.owner;
    bool found = false;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      final now = container.read(letterClock)();
      found =
          await lettersDue(container.read(letterRepository), owner, now) &&
          await widget.repo.diaryOwner() == owner;
    } catch (_) {
      found = false;
    }
    if (active && ticket == checkId && owner == widget.owner) {
      setState(() => hasLetter = found);
      changed?.call();
    }
  }

  Future<void> refresh() async {
    checkLetters();
    checkEnvelopes();
    if (!active || !ready || busy) return;
    final ticket = controls;
    busy = true;
    try {
      if (await widget.repo.diaryOwner() != widget.owner) {
        if (valid) clear();
        return;
      }
      try {
        await pollDrafts();
        await checkBirthday(
          widget.owner,
          () async => await verifyOwner() && ticket == controls,
        );
      } catch (_) {
        // Retry next foreground check without blocking other reminders.
      }
      try {
        await checkAnniversaries();
      } catch (_) {
        // Retry independently of shared reminders on the next foreground check.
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
          if (i == 1 && !rule.personal && notifiedTodos.isNotEmpty) {
            final previous = seen.length;
            seen.addAll(notifiedTodos.map(token));
            if (previous != seen.length && !await save()) continue;
          }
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
                  ticket == controls &&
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
      isLabelVisible:
          (valid && (hasLetter || hasEnvelope)) ||
          pendingDrafts.isNotEmpty ||
          counts.values.any((n) => n > 0),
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
    final time = await pickRecordTime(
      context,
      TimeOfDay(hour: m ~/ 60, minute: m % 60),
      helpText: start ? '静默开始' : '静默结束',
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
            final time = await pickRecordTime(
              context,
              TimeOfDay(hour: rule.check ~/ 60, minute: rule.check % 60),
              helpText: '检查时间',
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
          tooltip: "条件草稿",
          icon: Badge(
            isLabelVisible: b.pendingDrafts.isNotEmpty,
            child: const Icon(Icons.auto_awesome_outlined),
          ),
          onPressed: !b.active
              ? null
              : () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => _Drafts(b)),
                ),
        ),
        IconButton(
          tooltip: '生日规则',
          icon: const Icon(Icons.cake_outlined),
          onPressed: !b.valid
              ? null
              : () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => _BirthdayPage(b)),
                ),
        ),
        IconButton(
          tooltip: '免费额度',
          icon: const Icon(Icons.cloud_outlined),
          onPressed: !b.valid
              ? null
              : () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => _QuotaPage(b.widget.repo)),
                ),
        ),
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
              const AssistanceButton(),
              if (b.hasEnvelope)
                TextButton(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            Envelopes(b.widget.repo, b.widget.owner),
                      ),
                    );
                    if (mounted) b.checkEnvelopes();
                  },
                  child: const Text('有信封到期，请本人核对'),
                ),
              if (b.hasLetter)
                TextButton(
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const Diary(initialView: DiaryView.history),
                      ),
                    );
                    if (mounted) b.checkLetters();
                  },
                  child: const Text('有信到期，前往个人时光'),
                ),
              const Text(
                '本机前台每分钟检查共享待办变更与成长活动、纪念日（到期）、逾期待办、照护与代管交接。静默结束后再次核对。起止相同表示不静默。',
              ),
              if (defaultTargetPlatform == TargetPlatform.iOS)
                Text(
                  usesAnniversaryAlerts
                      ? '单独设置时间的纪念日和待办由 iOS 定时通知，可在对应记录中关闭。'
                      : '单条待办的「到时提醒我」由 iOS 单独发送，可在待办里关闭。',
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

class _QuotaPage extends StatefulWidget {
  const _QuotaPage(this.repo);
  final IdentityRepository repo;
  @override
  State<_QuotaPage> createState() => _QuotaPageState();
}

class _QuotaPageState extends State<_QuotaPage> {
  final revision = IdentityRepository.sessionRevision.value;
  PersonalQuota? quota;
  int? free;
  Usage? usage;
  MigrationView? alert;
  int checkNumber = 0;
  String cloudStatus = '';
  bool get active =>
      mounted && revision == IdentityRepository.sessionRevision.value;

  List<int>? space;
  String? last;
  bool timeError = false;
  bool get lowSpace =>
      space != null && space!.first < utf8.encode('虚构原件 · 春游').length;
  Future<void> measure() async {
    List<int>? values;
    try {
      values = await alerts.invokeListMethod<int>('space');
    } catch (_) {
      // Keep location controls available when the OS cannot report space.
    }
    if (active) setState(() => space = values);
  }

  String backupStatus(String owner, int id) {
    if (usage == null) return '样例 $id · 备份待核对';
    return '样例 $id · ${verified(owner, id) ? "模拟试存校验一致，未备份" : "未备份"}';
  }

  bool verified(String owner, int id) {
    final snapshot = usage;
    if (snapshot == null || snapshot.owner != owner) return false;
    final checksum = sha256
        .convert(utf8.encode(sampleText(owner, id)))
        .toString();
    return snapshot.files.any((f) => f.sample == id && f.checksum == checksum);
  }

  Future<void> cloud(PersonalQuota q, int id, {bool export = false}) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      cloudStatus = '';
    });
    try {
      if (export) {
        final data = await widget.repo.authenticated(
          (a, t) => a.exportSample(QuotaSample(sample: id), t),
        );
        if (!active || data.content != sampleText(q.owner, id)) {
          throw StateError('content');
        }
        final dir = await openAttachments(q.owner, 'quota-demo', 'exports');
        final file = await File('${dir.path}/spring-$id.txt')
            .writeAsString(data.content, flush: true);
        if (await file.readAsString() != data.content) {
          throw StateError('readback');
        }
        cloudStatus = '已导出到本机并读回春游样例 $id';
      } else {
        final result = await widget.repo.authenticated(
          (a, t) => a.uploadSample(
            QuotaUpload(sample: id, content: sampleText(q.owner, id)),
            t,
          ),
        );
        if (!active || result.owner != q.owner) return;
        usage = result;
        if (result.created && verified(q.owner, id)) {
          last = DateTime.now().toIso8601String();
          try {
            await vault.write(
              key: '${IdentityRepository.sessionKey}.backup-time-${q.owner}',
              value: last,
            );
            timeError = false;
          } catch (_) {
            timeError = true;
          }
        }
        cloudStatus = [
          if (result.checkSpace) '已达 80%，请检查用量',
          if (result.migrateFiles) '已达 95%，请清理或迁移',
          if (!result.accepted)
            '样例 $id 空间不足，未备份'
          else if (!result.checkSpace && !result.migrateFiles)
            '样例 $id 已在模拟云端',
        ].join('\n');
      }
    } catch (_) {
      cloudStatus = export ? '无法导出，请核对样例是否已上传' : '上传未确认，请联网重试';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> checkGrant() async {
    final check = ++checkNumber;
    try {
      final value = await widget.repo.freeGB();
      if (!active) return;
      setState(() => free = value);
      final result = await widget.repo.authenticated((a, t) => a.quotaUsage(t));
      if (active && result.owner == await widget.repo.diaryOwner() && active) {
        if (check != checkNumber) return;
        setState(() {
          usage ??= result;
          alert = null;
        });
        if (result.usedBytes > result.limitBytes) {
          final reminder = await widget.repo.authenticated(
            (a, t) => a.reviewMigration(
              MigrationRequest(
                owner: result.owner,
                action: 'remind',
                version: '',
              ),
              t,
            ),
          );
          if (active &&
              check == checkNumber &&
              reminder.owner == result.owner &&
              reminder.excess > 0) {
            setState(() => alert = reminder);
          }
        }
      }
    } catch (_) {
      // Local choices remain available even when the service is unreachable.
    }
  }

  Future<void> probe(PersonalQuota q) async {
    setState(() {
      busy = true;
      status = '';
    });
    Directory? scratch;
    try {
      final target = await openAttachments(
        q.owner,
        'quota-demo',
        q.ownDevice ? 'device' : 'local',
      );
      scratch = await target.createTemp('probe');
      final sample = utf8.encode('虚构原件 · 春游');
      final file = await File('${scratch.path}/sample.txt')
          .writeAsBytes(sample, flush: true);
      if (sha256.convert(await file.readAsBytes()) != sha256.convert(sample)) {
        throw StateError('checksum');
      }
      status = q.ownDevice ? '模拟自有设备读回一致，未备份' : '本机读回一致，未备份';
    } catch (_) {
      status = '试存失败，未备份。请检查手机空间或另选位置';
    } finally {
      try {
        await scratch?.delete(recursive: true);
      } catch (_) {
        status = '样例清理失败';
      }
      if (mounted) setState(() => busy = false);
    }
  }

  bool busy = false;
  String status = '';
  @override
  void initState() {
    super.initState();
    measure();
    checkGrant();
    update();
  }

  List<String> copies = [];
  List<BackupInfo> archives = [];
  LifeBoard? board;
  final choices = <String, String>{};
  int count = 0;
  String key(String item) =>
      '${IdentityRepository.sessionKey}.scope.${quota!.owner}.$item';

  Future<void> refreshScope([String? item, String? value]) async {
    if (!active || busy || quota == null) return;
    setState(() {
      busy = true;
      board = null;
      status = '';
    });
    final owner = quota!.owner;
    try {
      if (await widget.repo.diaryOwner() != owner || !active) return;
      if (item != null) {
        await vault.write(
          key: key('迁移授权'),
          value: DateTime.now().microsecondsSinceEpoch.toString(),
        );
        await vault.write(key: key(item), value: value);
      }
      final latest = await widget.repo.authenticated((a, t) => a.lifeBoard(t));
      if (!active || latest.scopes.any((s) => s.account != owner)) return;
      final prefs = <String, String>{};
      for (final k in [
        '照片',
        '视频',
        '个人',
        for (final s in latest.scopes) grantKey(s),
      ]) {
        prefs[k] = await vault.read(key: key(k)) ?? '';
      }
      final rows = prefs['个人'] == '1'
          ? await diaryRows(owner)
          : <Map<String, dynamic>>[];
      if (!active || await widget.repo.diaryOwner() != owner || !active) return;
      final index = await widget.repo.authenticated((a, t) => a.backupIndex(t));
      if (!active || await widget.repo.diaryOwner() != owner || !active) return;
      final prefix = await _dailyKey(widget.repo, owner);
      final checked = {
        for (final e in index.entries)
          e.archive: await vault.read(key: '$prefix.checked.${e.archive}'),
      };
      if (!active || await _dailyKey(widget.repo, owner) != prefix || !active) {
        return;
      }
      archives = index.entries;
      copies = [
        for (final e in index.entries)
          '${e.scope} · ${DateTime.fromMillisecondsSinceEpoch(e.created * 1000).toString().substring(0, 16)} · ${e.total} 块 · ${e.scope == "个人" ? "端到端加密" : "服务端加密"} · ${e.verifiedAt > 0 ? '历史包异机核验通过 · 仅限当时版本 · 校验于 ${DateTime.fromMillisecondsSinceEpoch(e.verifiedAt * 1000).toString().substring(0, 16)}' : '异机待核验'} · 编号 ${e.archive}${checked[e.archive] == null ? '' : ' · 最近自动读回一致 ${checked[e.archive]}'}',
      ];
      choices
        ..clear()
        ..addAll(prefs);
      count = rows.where((r) => personalEligible(owner, r)).length;
      board = latest;
    } catch (_) {
      status = '范围待核对，请联网重试';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget copyButton(LifeBoard source, String? grant, String label) {
    final owner = quota!.owner;
    final option = grant ?? '个人';
    Future<bool> matches() async {
      if (await vault.read(key: key(option)) != '1') return false;
      if (grant == null) {
        for (final kind in ['照片', '视频']) {
          if ((await vault.read(key: key(kind)) ?? '') != choices[kind]) {
            return false;
          }
        }
      }
      return true;
    }

    return BackupButton(
      key: ObjectKey(
        grant == null
            ? source
            : source.scopes.firstWhere((s) => grantKey(s) == grant),
      ),
      scope: label,
      owner: owner,
      send: (request) async {
        if (request.action != 'cancel' &&
            (!active ||
                board != source ||
                !await matches() ||
                await widget.repo.diaryOwner() != owner)) {
          throw StateError('scope');
        }
        return widget.repo.authenticated((a, t) => a.backupBlock(request, t));
      },
      personal: grant == null,
      snapshot: () async {
        if (!active ||
            board != source ||
            await widget.repo.diaryOwner() != owner ||
            !await matches()) {
          throw StateError('scope');
        }
        final fresh = await widget.repo.authenticated((a, t) => a.lifeBoard(t));
        return buildBackup(
          owner,
          label,
          grant,
          fresh,
          choices,
          () async =>
              active &&
              board == source &&
              await widget.repo.diaryOwner() == owner,
        );
      },
    );
  }

  List<Widget> scopeControls(LifeBoard data) => [
    const Text(
      '账号、档案、关系、权限与协作按授权同步。选择范围后单独创建副本。云副本仅含选择云（本地模拟）的记录，家庭只含本人已获授权的共享文字。排除密钥、凭据、草稿和助手记忆。',
    ),
    if (copies.isNotEmpty) ...[
      const Text('隔离服务副本 · 恢复前需重新核对'),
      for (final (i, copy) in copies.indexed) ...[
        Text(copy),
        RestoreButton(
          key: ObjectKey(archives[i]),
          info: archives[i],
          owner: quota!.owner,
          repo: widget.repo,
          active: () => active && board == data,
        ),
      ],
    ],
    for (final kind in ['照片', '视频']) ...[
      Text('$kind · ${mediaDestination(choices, kind)}'),
      Wrap(
        children: [
          for (final dest in ['仅本机', '自有设备', '云'])
            TextButton(
              key: ValueKey('$kind-$dest'),
              onPressed: () => refreshScope(kind, dest),
              child: Text('$kind存到$dest'),
            ),
        ],
      ),
    ],
    if (choices.containsValue('自有设备')) ...[
      const Text('自有设备需另行连接 NAS。仅手动复制勾选的私人原件，本机原件保留。'),
      if (choices['个人'] == '1')
        TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => _NasPage(this, data)),
          ),
          child: const Text('连接 NAS 与查看预览'),
        ),
    ],
    SwitchListTile(
      title: const Text('个人备份 · 私人日记'),
      subtitle: Text('本机加密，仅含逐篇勾选的 $count 篇'),
      value: choices['个人'] == '1',
      onChanged: (v) => refreshScope('个人', v ? '1' : '0'),
    ),
    for (final s in data.scopes)
      SwitchListTile(
        key: ValueKey('backup-${s.family}'),
        title: Text('家庭备份 · ${s.name} · ${s.family.substring(0, 8)}'),
        subtitle: Text(
          !s.enabled
              ? '未授权'
              : '本人已分享文字 ${familyTexts(quota!.owner, choices[grantKey(s)] == '1' ? grantKey(s) : null, data).length} 条',
        ),
        value: s.enabled && choices[grantKey(s)] == '1',
        onChanged: !s.enabled
            ? null
            : (v) => refreshScope(grantKey(s), v ? '1' : '0'),
      ),
    if (choices['个人'] == '1') copyButton(data, null, '个人'),

    for (final s in data.scopes)
      if (s.enabled && choices[grantKey(s)] == '1')
        copyButton(data, grantKey(s), s.family),
  ];

  Future<void> update([bool? own]) async {
    if (busy || revision != IdentityRepository.sessionRevision.value) return;
    setState(() {
      busy = true;
      status = '';
    });
    try {
      quota = await widget.repo.personalQuota(ownDevice: own);
      if (active && quota != null && own == null) {
        try {
          last = await vault.read(
            key: '${IdentityRepository.sessionKey}.backup-time-${quota!.owner}',
          );
        } catch (_) {
          timeError = true;
        }
      }
      status = quota == null
          ? '请重新登录'
          : own == null
          ? ''
          : '已保存到本机';
    } catch (_) {
      status = '无法核对，请重新打开';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('免费额度')),
    body: ValueListenableBuilder(
      valueListenable: IdentityRepository.sessionRevision,
      builder: (context, current, _) {
        final q = quota;
        if (current != revision) return const Center(child: Text('请重新登录'));
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (q != null) ...[
                Text(
                  free == null ? '个人云空间 · 待联网核对' : '个人云空间 · $free GB',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                const Text('每个账号独享一份，加入多个家庭不叠加。只建档未开账号不分配额度。全部功能免费，无需扩容。'),
                if (alert case final reminder?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      reminder.deadline.isEmpty
                          ? '超额提醒 · 降级时间待核对，保留副本，可导出'
                          : '超额提醒 · ${reminder.days == 0
                                ? "迁移期已到"
                                : reminder.days == 1
                                ? "最后一天"
                                : "剩余 ${reminder.days} 天"} · 请查看降级迁移清单，截止 ${DateTime.parse(reminder.deadline).toLocal()}',
                    ),
                  ),
                ServiceExit(
                  widget.repo,
                  q.owner,
                  key: ValueKey("exit-${q.owner}"),
                ),
                CapacityPanel(widget.repo, q.owner, () {
                  if (active) {
                    setState(() {
                      usage = null;
                      alert = null;
                    });
                    checkGrant();
                  }
                }, key: ValueKey('capacity-${q.owner}')),
                const Divider(height: 36),
                Text('存储状态', style: Theme.of(context).textTheme.titleLarge),
                Text(
                  space == null
                      ? '手机空间待核对'
                      : '手机剩余 ${space!.first} 字节 · 秧秧占用 ${space!.last} 字节',
                ),
                TextButton(
                  onPressed: measure,
                  child: const Text('刷新本机空间（应用数据和缓存，不含安装包）'),
                ),
                const Text('原件仅在手机，手机丢失或卸载可能无法找回。空间不足时可改选自有设备，确认副本前请保留原件。'),
                OriginalList(
                  key: ValueKey('originals-${q.owner}'),
                  owner: q.owner,
                  active: () => active && quota?.owner == q.owner,
                ),
                if (lowSpace) const Text('手机空间不足，请另选位置。模拟试存也需要手机空间。'),
                OutlinedButton(
                  onPressed: busy ? null : () => refreshScope(),
                  child: const Text('核对同步和备份内容'),
                ),
                DailyControls(
                  key: ValueKey(q.owner),
                  repo: widget.repo,
                  owner: q.owner,
                  board: board,
                  choices: choices,
                ),
                if (board case final data?) ...scopeControls(data),
                const Text('原件存放偏好（模拟试存）'),
                for (final own in [false, true])
                  ListTile(
                    title: Text(own ? '自有设备' : '仅本机'),
                    leading: Icon(
                      q.ownDevice == own
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                    ),
                    selected: q.ownDevice == own,
                    onTap: busy ? null : () => update(own),
                  ),
                OutlinedButton(
                  onPressed: busy || lowSpace ? null : () => probe(q),
                  child: const Text('试存并读回虚构样例'),
                ),
                const Text('试存使用本机隔离目录模拟目标，读回后清理。'),
                const Text('此项仅用于额度试存。分媒体备份请在同步和备份内容中设置。'),
              ],
              if (busy) const LinearProgressIndicator(),
              Text(status),
              if (q != null) ...[
                const Divider(),
                Text(
                  usage == null
                      ? '模拟同步进度待核对'
                      : '模拟同步进度 ${sizes.keys.where((id) => verified(q.owner, id)).length}/4',
                ),
                Text('最近试存时间（模拟样例） · ${last ?? "暂无记录"}'),
                if (timeError) const Text('无法读写本机时间记录'),
                const Text('模拟云空间 · 每 GB 缩为 1000 字节，仅上传虚构样例'),
                Text(
                  usage == null
                      ? '用量待核对'
                      : '已用 ${usage!.usedBytes} / ${usage!.limitBytes} 字节',
                ),
                if (usage != null && usage!.usedBytes >= usage!.limitBytes)
                  const Text('已满额，暂停新增云文件。本机和自有设备仍可用。'),
                Semantics(liveRegion: true, child: Text(cloudStatus)),
                for (final entry in sizes.entries) ...[
                  Text(backupStatus(q.owner, entry.key)),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: busy ? null : () => cloud(q, entry.key),
                          child: Text('上传样例 ${entry.key} · ${entry.value} 字节'),
                        ),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => cloud(q, entry.key, export: true),
                        child: Text('导出样例 ${entry.key}'),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        );
      },
    ),
  );
}

const sizes = {1: 4000, 2: 750, 3: 250, 4: 250};
String sampleText(String owner, int id) {
  final prefix = '虚构春游 · $owner · $id';
  return prefix + '.' * (sizes[id]! - utf8.encode(prefix).length);
}

class _BirthdayPage extends StatefulWidget {
  const _BirthdayPage(this.b);
  final _BellState b;
  @override
  State<_BirthdayPage> createState() => _BirthdayState();
}

class _BirthdayState extends State<_BirthdayPage> {
  final phrase = TextEditingController(),
      md = TextEditingController(),
      lead = TextEditingController(),
      hour = TextEditingController(text: '9'),
      end = TextEditingController();
  String message = '';
  bool busy = false, auto = false;
  _BellState get b => widget.b;
  @override
  void dispose() {
    for (final c in [phrase, md, lead, hour, end]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> preview() async {
    if (phrase.text.trim().isNotEmpty && lead.text.trim().isNotEmpty) {
      setState(() => message = '描述和手动天数请只填一项');
      return;
    }
    final days = phrase.text.trim().isEmpty
        ? int.tryParse(lead.text)
        : parseLead(phrase.text);
    final h = int.tryParse(hour.text);
    final expiry = DateTime.tryParse(end.text);
    final now = DateTime.now();
    late DateTime due;
    try {
      if (days == null ||
          days < 1 ||
          days > 365 ||
          h == null ||
          h < 0 ||
          h > 23 ||
          expiry == null ||
          dayCode(expiry) != end.text ||
          !RegExp(r'^[0-9]{4}$').hasMatch(md.text)) {
        throw const FormatException();
      }
      due = nextBirthdayAlert(now, md.text, days, h);
      if (!inTerm(due, end.text)) throw const FormatException();
    } on FormatException {
      setState(() => message = '请核对描述、生日、提前 1–365 天、0–23 时和期限，期限须包含下次提醒');
      return;
    }
    final rule = (md: md.text, days: days, hour: h, end: end.text);
    final continuous = auto;
    setState(() => busy = true);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (context, _, child) => !b.valid
              ? const AlertDialog(title: Text('请重新登录'))
              : AlertDialog(
                  scrollable: true,
                  title: const Text('核对生日规则'),
                  content: Text(
                    '每年 ${rule.md}${rule.md == "0229" ? "（平年按 2 月 28 日）" : ""} 生日提前 $days 天\n下次 ${dayCode(due)} 本地 $h 时\n创建到期待办 · 仅本人 · 本机个人空间\n至 ${rule.end}（含）\n${continuous ? "替换原持续授权，提醒当天前台检查时自动创建" : "逐次确认，仅创建本次，不改变已有授权"}\n不会通知家人',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(continuous ? '确认持续授权' : '确认创建'),
                    ),
                  ],
                ),
        ),
      );
      if (ok != true || !mounted || !b.valid) return;
      if (dayCode(now) != dayCode(DateTime.now())) {
        message = '日期已变，请重新预览';
        return;
      }
      if (continuous) b.controls++;
      message = await checkBirthday(
        b.widget.owner,
        b.verifyOwner,
        confirm: rule,
        expectedDue: due,
        automatic: continuous,
      );
      auto = false;
    } catch (_) {
      message = '保存失败，请核对账号后重试';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: IdentityRepository.sessionRevision,
    builder: (context, _, child) => Scaffold(
      appBar: AppBar(title: const Text('生日规则')),
      body: !b.valid
          ? const Text('请重新登录')
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (final field in [
                  (phrase, '描述（如生日提前 30 天提醒我）'),
                  (lead, '或手动填提前天数（留空描述）'),
                  (md, '生日 MMDD'),
                  (hour, '本地整点 0–23'),
                  (end, '截止日期 YYYYMMDD'),
                ])
                  TextField(
                    controller: field.$1,
                    decoration: InputDecoration(labelText: field.$2),
                    keyboardType: field.$1 == phrase
                        ? TextInputType.text
                        : TextInputType.number,
                  ),
                SwitchListTile(
                  title: const Text('持续授权自动创建'),
                  value: auto,
                  onChanged: (v) => setState(() => auto = v),
                ),
                FilledButton(
                  onPressed: busy ? null : preview,
                  child: const Text('预览规则'),
                ),
                Text(message),
              ],
            ),
    ),
  );
}
