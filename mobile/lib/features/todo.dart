import 'reading_plan.dart';
import 'allowance.dart';
import 'child_privacy.dart';
import 'weekend.dart';
import "card_opening.dart";
import "pickups.dart";
import "enrollment.dart";
import 'calendar.dart' show TodaySources, SharedCalendar;
import 'hospital_bag.dart';
import 'purchase_receipt.dart';

import 'package:uuid/uuid.dart';

import 'inventory_batch.dart';
import 'inventory.dart';
import 'expenses.dart';
import 'shared_review.dart';
import 'task_week.dart';
import 'voice_notes.dart';
import 'reminders.dart'
    show
        cancelTodoReminder,
        todoNotificationWarning,
        openNotificationSettings,
        todoPermissionIssue,
        scheduleTodoReminder,
        todoReminderKey,
        todoReminders;

import 'dart:convert';

import 'delete_dialog.dart';
import 'moment_record.dart';
import 'moment.dart';
import '../app/design.dart';

import 'dart:async';

import '../api/client.g.dart';
import '../api/transport.dart' show ApiFailure;
import 'identity/data/identity_repository.dart';

import 'package:material_ui/material_ui.dart';

import 'diary_store.dart';

String dueText(DateTime d) =>
    d.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
String dueLabel(int ms, DateTime now) {
  if (ms == 0) return '未设到期时间';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final status = ms <= now.millisecondsSinceEpoch
      ? '逾期'
      : DateUtils.isSameDay(d, now.toLocal())
      ? '今天到期'
      : '未到期';
  return '$status · ${dueText(d)}（本地时间）';
}

int? parseDue(String raw) {
  final d = DateTime.tryParse(raw);
  if (d == null || d.year < 1971 || d.year > 2100 || dueText(d) != raw) {
    return null;
  }
  return d.millisecondsSinceEpoch;
}

// Unscheduled open tasks follow today. Once done they stay on their completion day.
DateTime taskDay(TodoRow task, DateTime today) {
  final ms = task.due != 0
      ? task.due
      : task.mine != 0
      ? task.mine
      : task.peer;
  return ms == 0
      ? DateUtils.dateOnly(today)
      : DateTime.fromMillisecondsSinceEpoch(ms);
}

Widget taskRow(
  TodoRow item, {
  Key? key,
  required VoidCallback? open,
  required VoidCallback? complete,
  bool reminder = false,
  bool showDay = false,
}) {
  final done = item.mine != 0 || item.peer != 0;
  final due = item.due == 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(item.due);
  final assigned = remoteTodo(item);
  return MomentRow(
    key: key,
    kind: MomentKind.todo,
    title: item.title,
    shared: assigned,
    done: done,
    reminder: reminder && !done,
    meta: due == null
        ? null
        : '${showDay ? "${due.month}/${due.day} " : ""}${dueText(due).substring(11)}',
    leading: done
        ? const Icon(
            Icons.check_circle_rounded,
            color: Leaf.green,
            semanticLabel: '待办已完成',
          )
        : assigned
        ? null
        : IconButton(
            tooltip: '完成 · ${item.title}',
            onPressed: complete,
            icon: const Icon(
              Icons.circle_outlined,
              color: Leaf.green,
              semanticLabel: '待完成',
            ),
          ),
    onTap: open,
  );
}

class Todos extends StatefulWidget {
  const Todos({
    super.key,
    required this.repo,
    required this.owner,
    required this.verify,
    this.clock = DateTime.now,
    this.initialDay,
    this.composing = false,
    this.onDayChanged,
    this.query = '',
    this.detailId,
  });
  final DateTime Function() clock;
  final DateTime? initialDay;
  final bool composing;
  // When embedded in 时光, a null date means all days.
  final ValueChanged<DateTime>? onDayChanged;
  final String? detailId;
  final String query;
  final IdentityRepository repo;
  final String owner;
  final Future<bool> Function() verify;
  @override
  State<Todos> createState() => TodosState();
}

class TodosState extends State<Todos> with WidgetsBindingObserver {
  // 打开一个入口时销毁另一个入口的结果和请求，避免同时显示两个家庭。
  int calendarEpoch = 0, todayEpoch = 0, bagEpoch = 0;
  // 隔离输入框滚动位置与外层折叠状态，避免读取到同一存储键。
  final calendarStorage = PageStorageBucket();

  final shiftRevision = ValueNotifier(0);
  void invalidateShift() {
    shiftRevision.value++;
    if (mounted) {
      setState(() {
        board = null;
        choosing = null;
      });
    }
  }

  Timer? tick;
  void refresh() {
    tick?.cancel();
    if (!mounted) return;
    setState(() {});
    tick = Timer(
      Duration(
        milliseconds: 60000 - widget.clock().millisecondsSinceEpoch % 60000,
      ),
      () {
        refresh();
        unawaited(refreshBoard());
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) shiftRevision.value++;
    if (state == AppLifecycleState.resumed) {
      refresh();
      unawaited(refreshReminders());
      unawaited(refreshBoard());
    }
    if (state == AppLifecycleState.paused) tick?.cancel();
  }

  Map<String, int> reminders = {};
  String? notificationWarning;
  bool editingTask = false;
  int reminderCheck = 0;
  static const _scheduledMessage = '已保存 · 已安排提醒';

  void replacePending(Map<String, int> scheduled) {
    if (message == _scheduledMessage) {
      final missing = items.any(
        (task) =>
            task.mine == 0 &&
            task.peer == 0 &&
            hasReminder(task) &&
            scheduled[todoReminderKey(widget.owner, task.id)] != task.due,
      );
      if (missing) {
        message = '未找到待发提醒，请重新设定到期时间';
      } else if (!items.any(hasReminder)) {
        message = '';
      }
    }
    reminders = Map.of(scheduled);
  }

  Future<void> refreshReminders() async {
    if (editingTask || !mounted) return;
    final check = ++reminderCheck;
    final scheduled = await todoReminders(pendingOnly: true);
    if (!mounted || editingTask || check != reminderCheck) return;
    final denied = message == todoPermissionIssue;
    final active = items.any(
      (task) => scheduled[todoReminderKey(widget.owner, task.id)] == task.due,
    );
    final warning = active || denied ? await todoNotificationWarning() : null;
    if (!mounted ||
        editingTask ||
        check != reminderCheck ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    setState(() {
      replacePending(scheduled);
      notificationWarning = active ? warning : null;
      if (denied && warning == null) message = '请再次打开待办，开启到时提醒';
    });
  }

  Future<void> goToSettings() async {
    if (!await openNotificationSettings() && mounted) {
      setState(() => notificationWarning = '请打开 iPhone 的「设置」→「通知」→「秧秧」');
    }
  }

  bool hasReminder(TodoRow row) =>
      row.due > widget.clock().millisecondsSinceEpoch &&
      reminders[todoReminderKey(widget.owner, row.id)] == row.due;

  Future<void> applyReminder(
    String id,
    int due,
    bool enabled, {
    bool requestPermission = true,
  }) async {
    final owner = widget.owner;
    final key = todoReminderKey(owner, id);
    reminderCheck++;
    if (!enabled) {
      await cancelTodoReminder(owner, id);
      reminders.remove(key);
      return;
    }
    final issue = await scheduleTodoReminder(
      owner,
      id,
      due,
      verify: current,
      clock: widget.clock,
      requestPermission: requestPermission,
    );
    if (!mounted) return;
    if (issue != null) {
      message = issue;
      reminders.remove(key);
    } else {
      reminders[key] = due;
      if (requestPermission) message = _scheduledMessage;
      notificationWarning = await todoNotificationWarning();
    }
  }

  void followDue(int due) {
    chosenDay = due == 0
        ? null
        : DateUtils.dateOnly(DateTime.fromMillisecondsSinceEpoch(due));
    if (mounted) {
      widget.onDayChanged?.call(
        chosenDay ?? DateUtils.dateOnly(widget.clock().toLocal()),
      );
    }
  }

  Future<void> taskSheet(TaskComposer editor) async {
    if (busy || editingTask) return;
    editingTask = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        enableDrag: false,
        builder: (_) => ValueListenableBuilder(
          valueListenable: IdentityRepository.sessionRevision,
          builder: (_, revision, _) =>
              revision == session ? editor : const SizedBox.shrink(),
        ),
      );
    } finally {
      editingTask = false;
    }
  }

  Future<void> editTiming(TodoRow row, AssignedTodo? sent) async {
    final old = sent?.dueMs ?? row.due;
    final initial = old == 0 ? null : DateTime.fromMillisecondsSinceEpoch(old);
    await taskSheet(
      TaskComposer(
        editTiming: true,
        clock: widget.clock,
        shared: sent != null,
        initialDate: initial ?? day,
        initialTitle: row.title,
        initialTime: initial == null ? null : TimeOfDay.fromDateTime(initial),
        initialReminder: hasReminder(row),
        onSave: (_, timing) => saveTiming(row, sent, timing),
      ),
    );
  }

  Future<bool> saveTiming(
    TodoRow row,
    AssignedTodo? sent,
    TaskTiming result,
  ) async {
    if (!mounted || busy) return false;
    final old = sent?.dueMs ?? row.due;
    if (sent != null && old != result.due) {
      await change(
        item: row,
        due: ChangeDue(
          requestId: sent.requestId,
          revision: sent.revision,
          dueMs: result.due,
        ),
        remind: result.remind,
      );
      return mounted &&
          !boardFailed &&
          board?.items.any(
                (r) => r.requestId == sent.requestId && r.dueMs == result.due,
              ) ==
              true;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await current()) throw StateError('identity');
      if (sent == null) {
        await todoDue(widget.owner, row.id, result.due, current);
      }
      await applyReminder(row.id, result.due, result.remind);
      followDue(result.due);
      if (mounted) await load();
      return mounted;
    } catch (_) {
      if (mounted) setState(() => message = '保存失败，请重新打开待办');
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget editPage(TodoRow row, AssignedTodo? sent) {
    final key = GlobalKey<TaskComposerState>();
    final oldDue = sent?.dueMs ?? row.due;
    final initial = oldDue == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(oldDue);
    final done = row.mine != 0 || row.peer != 0;
    final reminder = !done && hasReminder(row);
    final draft = privateDrafts[row.id];
    final pending = sent != null && !sent.accepted;
    editingTask = true;
    return RecordEditPage<({String title, TaskTiming timing})>(
      kind: MomentKind.todo,
      hint: pending
          ? '内容仅保存为私密草稿。修改到期时间后，对方也能看到新时间。'
          : sent != null && draft != null
          ? '已填入私密草稿。只改时间或提醒会保留草稿，单独保存内容后，${sent.name} 可见。'
          : sent != null
          ? '保存后，${sent.name} 可看到修改。提醒只在这台设备生效。'
          : done
          ? '待办已完成，仅可修改内容。'
          : '仅自己可见，保存后可指派给家人。',
      hasDraft: () => key.currentState?.hasDraft ?? false,
      fields: (save) => TaskComposer(
        key: key,
        embedded: true,
        clock: widget.clock,
        initialTitle: draft ?? row.title,
        initialDate: initial,
        initialTime: initial == null ? null : TimeOfDay.fromDateTime(initial),
        initialReminder: reminder,
        allowTiming: !done,
        editLabel: pending ? '保存私密草稿' : '保存修改',
        onSave: (title, timing) => save((title: title, timing: timing)),
      ),
      onSave: (value) async {
        final title = todoTitle(value.title);
        if (title == null) return '请填写有效的待办内容。';
        if (!mounted || busy || !await current()) return '请重新打开待办。';
        final timing = value.timing;
        final reschedule =
            !done && (timing.due != oldDue || timing.remind != reminder);
        // An existing private draft is not authorization to send it while
        // the owner is only adjusting a deadline or a device reminder.
        final rename = draft == null
            ? title != row.title
            : title != draft || !reschedule;
        if (!rename && !reschedule) return null;
        if (sent == null || pending) {
          setState(() {
            busy = true;
            message = '';
          });
          try {
            if (sent == null || rename) {
              await editTitle(
                widget.owner,
                row,
                title,
                current,
                shared: pending,
                dueMs: sent == null && timing.due != oldDue && !done
                    ? timing.due
                    : null,
              );
            }
            if (sent == null && reschedule) {
              await applyReminder(row.id, timing.due, timing.remind);
              if (timing.due != oldDue) followDue(timing.due);
            }
            if (mounted) await load();
          } finally {
            if (mounted) setState(() => busy = false);
          }
          if (sent == null || !reschedule) return null;
          if (!await current()) return '请重新打开待办。';
        }
        // The assignment API revisions content and deadline separately. Use
        // only the acknowledged edit's revision for a subsequent reschedule.
        var latest = sent;
        if (rename && sent.accepted) {
          await change(
            item: row,
            edit: EditTodo(
              requestId: sent.requestId,
              revision: sent.revision,
              title: title,
            ),
          );
          if (!mounted || boardFailed) return '内容未能确认，请核对私密草稿。';
          final updated = board?.items
              .where((r) => r.requestId == sent.requestId && r.title == title)
              .firstOrNull;
          if (updated == null) return '待办已变化，请返回详情核对。';
          latest = updated;
        }
        if (reschedule && (latest.senderMs != 0 || latest.recipientMs != 0)) {
          return '待办已完成，不能修改到期时间。';
        }
        if (reschedule && !await saveTiming(row, latest, timing)) {
          return rename ? '内容已保存，时间未能确认，请返回详情核对。' : '时间未能确认，请返回详情核对。';
        }
        return null;
      },
    );
  }

  DateTime? chosenDay;
  bool get inline => widget.onDayChanged != null;
  bool get allDays => inline && widget.initialDay == null;
  DateTime get day =>
      (inline ? widget.initialDay : chosenDay) ??
      DateUtils.dateOnly(widget.clock().toLocal());
  bool _matches(String title) =>
      widget.query.isEmpty ||
      '待办 $title'.toLowerCase().contains(widget.query.toLowerCase());

  Future<void> pickDay() async {
    final picked = await pickRecordDate(
      context,
      day,
      firstDate: DateTime(1971),
      lastDate: DateTime(2100, 12, 31),
      today: widget.clock().toLocal(),
    );
    if (picked != null && await current()) setState(() => chosenDay = picked);
  }

  final _composer = GlobalKey<TaskComposerState>();
  bool get saving => _composer.currentState?.saving ?? false;
  bool get hasDraft =>
      (_composer.currentState?.hasDraft ?? false) ||
      modifying != null ||
      choosing != null ||
      deleting != null;
  bool _incomingVisible(AssignedTodo row) =>
      row.incoming && _matches(row.title) && (allDays || onDay(row.dueMs));
  bool onDay(int ms) => DateUtils.isSameDay(
    ms == 0
        ? widget.clock().toLocal()
        : DateTime.fromMillisecondsSinceEpoch(ms),
    day,
  );

  bool _onTaskDay(TodoRow row) =>
      _matches(row.title) &&
      (allDays ||
          (serverRecordsEnabled
              ? DateUtils.isSameDay(taskDay(row, widget.clock()), day)
              : onDay(row.due)));

  final expanded = <String>{};
  Widget taskCard(TodoRow item) {
    if (inline) {
      return RecordLink(
        key: ValueKey(item.id),
        row: (open) => taskRow(
          item,
          open: busy ? null : open,
          complete: busy ? null : () => finish(item),
          reminder: hasReminder(item),
          showDay: allDays,
        ),
        detail: (_) => taskDetail(item),
        onClosed: () {
          if (choosing == item.id ||
              modifying?.id == item.id ||
              deleting?.row.id == item.id) {
            setState(() {
              modifying = null;
              deleting = null;
              choosing = null;
              draft.clear();
            });
          }
        },
      );
    }
    final open = expanded.contains(item.id) || choosing == item.id;
    if (open || item.state != null || item.mine != 0 || item.peer != 0) {
      return card([
        if (open)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      expanded.remove(item.id);
                      choosing = null;
                    }),
              child: const Text('收起'),
            ),
          ),
        ...controls(item).body,
      ]);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Surface(
        padding: 0,
        child: ListTile(
          contentPadding: const EdgeInsets.only(left: 4, right: 16),
          horizontalTitleGap: 6,
          leading: IconButton(
            tooltip: '完成 · ${item.title}',
            onPressed: busy ? null : () => finish(item),
            icon: const Icon(Icons.circle_outlined, color: Leaf.green),
          ),
          title: Text(item.title),
          subtitle: item.due == 0
              ? null
              : Text(dueLabel(item.due, widget.clock()), style: Leaf.caption),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasReminder(item))
                const Icon(
                  Icons.notifications_active_outlined,
                  color: Leaf.green,
                  semanticLabel: '已开启到时提醒',
                  size: 19,
                ),
              const Icon(Icons.expand_more),
            ],
          ),
          onTap: () => setState(() => expanded.add(item.id)),
        ),
      ),
    );
  }

  List<TodoRow> items = [];
  bool busy = true;
  String message = '';
  @override
  void initState() {
    super.initState();
    IdentityRepository.receiptScope.addListener(invalidateShift);
    WidgetsBinding.instance.addObserver(this);
    refresh();
    chosenDay = widget.initialDay;
    unawaited(
      load().then((_) async {
        if (mounted) await refreshBoard();
      }),
    );
  }

  @override
  void didUpdateWidget(Todos oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.composing && !widget.composing) {
      unawaited(refreshBoard());
    }
  }

  @override
  void dispose() {
    IdentityRepository.receiptScope.removeListener(invalidateShift);
    shiftRevision.value++;
    WidgetsBinding.instance.removeObserver(this);
    tick?.cancel();
    draft.dispose();

    super.dispose();
  }

  Map<String, String> privateDrafts = {};
  List<TodoRow> bin = [];
  ({TodoRow row, AssignedTodo? sent, String status})? deleting;

  int days = 30;
  Future<void> recover(TodoRow r, String? reason) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      int? receipt;
      if (remoteTodo(r)) {
        final b = await widget.repo.authenticated((api, t) => api.todoBoard(t));
        receipt = b.deleted.where((d) => d.todo == r.id).firstOrNull?.deletedMs;
      }
      if (!mounted) return;
      if (reason != null) {
        await eraseTrash(
          widget.owner,
          r.id,
          reason,
          widget.verify,
          todo: r,
          receipt: receipt,
        );
      } else {
        await restoreTodo(widget.owner, r, widget.verify, receipt: receipt);
      }
      if (mounted) {
        setState(() => message = reason != null ? '已永久清除' : '已恢复为私人待办，未恢复指派');
      }
    } catch (_) {
      if (mounted) setState(() => message = '操作未完成，请核对期限、权限和网络');
    }
    if (mounted) await load();
  }

  Widget deletion(TodoRow row, AssignedTodo? sent, String status) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('删除待办？', style: Leaf.title),
      const SizedBox(height: 12),
      Text(row.title),
      const Text('创建人 · 我'),
      if (sent == null || !sent.accepted) const Text('负责人 · 尚未确定'),
      Text(status),
      Text(dueLabel(row.due, widget.clock())),
      Text(row.mine != 0 || row.peer != 0 ? '已完成' : '未完成'),
      if (sent != null) const Text('停止共享，对方将不再看到这项安排。'),
      if (serverRecordsEnabled)
        const Text('删除后无法恢复，待办草稿和本机提醒会一并清除。相关日记保留。')
      else ...[
        if (row.state?.startsWith('draft:') == true)
          const Text('待发送指派一并移入回收站。'),
        const Text('默认保留 30 天。相关日记保留。'),
        DropdownButton<int>(
          value: days,
          items: [
            for (final d in [30, 7])
              DropdownMenuItem(value: d, child: Text('回收站 $d 天')),
          ],
          onChanged: (v) => setState(() => days = v!),
        ),
      ],
      TextButton(
        onPressed: () => setState(() => deleting = null),
        child: const Text('取消删除'),
      ),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: Leaf.clay),
        onPressed: () => confirmTrash(row, sent),
        child: const Text(serverRecordsEnabled ? '永久删除' : '移入回收站'),
      ),
    ],
  );

  Future<void> confirmTrash(TodoRow row, AssignedTodo? sent) async {
    if (busy || deleting == null) return;
    setState(() => deleting = null);
    if (sent != null) {
      await change(
        item: row,
        remove: TrashTodo(
          requestId: sent.requestId,
          revision: sent.revision,
          accepted: sent.accepted,
          senderMs: sent.senderMs,
          recipientMs: sent.recipientMs,
        ),
      );
      return;
    }
    setState(() {
      busy = true;
      choosing = null;
      message = '';
    });
    try {
      await trashRow(
        widget.owner,
        row,
        widget.verify,
        days: serverRecordsEnabled ? null : days,
        permanent: serverRecordsEnabled,
      );
      await cancelTodoReminder(widget.owner, row.id);
    } catch (_) {
      if (mounted) setState(() => message = '待办已变化，请重新核对');
    }
    if (mounted) await load();
  }

  Future<void> load() async {
    try {
      final queue = await statusQueue(widget.owner);
      final data = await todoRows(widget.owner);
      final removed = serverRecordsEnabled
          ? <TodoRow>[]
          : await todoRows(widget.owner, trash: true);
      final scheduled = await todoReminders(pendingOnly: true);
      final warning = scheduled.isEmpty
          ? null
          : await todoNotificationWarning();
      final drafts = await todoDrafts(widget.owner);
      if (mounted && await widget.verify() && mounted) {
        setState(() {
          pending = queue;
          items = data;
          replacePending(scheduled);
          notificationWarning = warning;
          bin = removed;
          privateDrafts = drafts;
          busy = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => message = '读取失败，请重新打开待办');
    }
  }

  Future<String?> _voiceTitle(String title) async {
    final scope = IdentityRepository.receiptScope.value;
    final page = VoiceNotes(widget.repo, widget.owner, draftTitle: title);
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (result == null ||
        !await current() ||
        !widget.composing ||
        IdentityRepository.receiptScope.value != scope) {
      return null;
    }
    return result;
  }

  Future<void> createTask() => taskSheet(
    TaskComposer(initialDate: day, clock: widget.clock, onSave: saveTask),
  );

  Future<void> saveTask(String value, TaskTiming entry) async {
    if (!mounted || busy) return;
    final title = todoTitle(value);
    if (title == null) {
      setState(() => message = '请输入 1 至 120 个字符的单行待办');
      return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await current()) throw StateError('identity');
      final next = await todoRows(
        widget.owner,
        append: title,
        dueMs: entry.due,
        verify: widget.verify,
      );
      if (!mounted) return;
      message = serverRecordsEnabled ? '已保存' : '已保存到本机';
      if (entry.remind) await applyReminder(next.first.id, entry.due, true);
      if (!mounted) return;
      followDue(entry.due);
      setState(() => items = next);
    } catch (_) {
      if (mounted) setState(() => message = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Map<String, String> pending = {};
  final session = IdentityRepository.sessionRevision.value;
  Future<bool> current() async =>
      mounted &&
      await widget.verify() &&
      mounted &&
      session == IdentityRepository.sessionRevision.value;

  Future<void> discardStatus(String id, String value) async {
    final remaining = await statusQueue(
      widget.owner,
      id: id,
      discard: value,
      verify: current,
    );
    if (await current()) setState(() => pending = remaining);
  }

  TodoBoard? board;
  bool readingBoard = false, boardFailed = false;
  int boardRevision = 0;

  Future<void> refreshBoard() async {
    if (widget.composing || busy || editingTask || readingBoard) return;
    readingBoard = true;
    final revision = boardRevision;
    final scope = IdentityRepository.receiptScope.value;
    Future<bool> valid() async =>
        await current() &&
        revision == boardRevision &&
        scope == IdentityRepository.receiptScope.value;
    try {
      if (!await valid()) return;
      final result = await widget.repo.authenticated((api, token) async {
        if (!await valid()) throw StateError('identity');
        return api.todoBoard(token);
      });
      if (!await valid() || busy || editingTask || revision != boardRevision) {
        return;
      }
      busy = true;
      try {
        await reconcileBoard(result, valid: valid);
        if (!await valid()) return;
        board = result;
        boardFailed = false;
        await load();
      } finally {
        if (mounted) setState(() => busy = false);
      }
    } catch (_) {
      if (await current() && revision == boardRevision) {
        setState(() => boardFailed = true);
      }
    } finally {
      readingBoard = false;
    }
  }

  Future<void> reconcileBoard(
    TodoBoard result, {
    String? editedId,
    String? purchaseId,
    required Future<bool> Function() valid,
    bool remind = false,
  }) async {
    if (!await valid()) return;
    for (final r in result.items) {
      if (!r.incoming &&
          (r.rotated || r.planned > 0) &&
          !items.any((item) => item.id == r.todo)) {
        await rememberTurn(
          widget.owner,
          r.todo,
          r.title,
          r.dueMs,
          r.senderMs,
          r.recipientMs,
          valid,
        );
      }
    }
    if (!await valid()) return;

    for (final row in items) {
      if (!await valid()) return;
      final handing =
          row.state?.startsWith('handoff:') == true || purchaseId == row.id;
      final receipt = result.deleted.where((d) => d.todo == row.id).firstOrNull;
      if (receipt != null) {
        if (handing) {
          await transitionRestock(widget.owner, row, valid, withdrawn: true);
          receiptEpoch++;
          continue;
        }
        await trashRow(
          widget.owner,
          row,
          valid,
          remoteMs: receipt.deletedMs,
          permanent: serverRecordsEnabled,
        );
        await cancelTodoReminder(widget.owner, row.id);
        continue;
      }
      final match = result.items
          .where((r) => !r.incoming && r.todo == row.id)
          .firstOrNull;
      if (handing && match?.accepted != true) continue;
      if (match != null && row.state != 'sent') {
        await todoState(widget.owner, row.id, 'sent', valid);
      }
      if (match != null &&
          (match.title != row.title ||
              match.dueMs != row.due ||
              match.senderMs != row.mine ||
              match.recipientMs != row.peer)) {
        await markTodo(
          widget.owner,
          row.id,
          match.senderMs,
          valid,
          peer: match.recipientMs,
          syncedDue: match.dueMs,
          syncedTitle: match.title,
        );
      }
      if (match == null) continue;
      if (match.senderMs != 0 || match.recipientMs != 0) {
        if (reminders.containsKey(todoReminderKey(widget.owner, row.id))) {
          await cancelTodoReminder(widget.owner, row.id);
        }
      } else if (editedId == row.id) {
        await applyReminder(row.id, match.dueMs, remind);
        followDue(match.dueMs);
      } else if (match.dueMs != row.due && hasReminder(row)) {
        await applyReminder(
          row.id,
          match.dueMs,
          true,
          requestPermission: false,
        );
      }
    }
  }

  String? choosing;
  final draft = TextEditingController();

  Future<void> change({
    int? preview,
    AssignedTodo? join,
    SendTodo? purchase,
    AssignedTodo? withdraw,
    bool selfDone = false,
    int count = 0,
    int paid = 0,
    AssignedTodo? rotate,
    TodoRow? item,
    String? local,
    Candidate? to,
    AssignedTodo? accept,
    AssignedTodo? complete,
    bool undo = false,
    ChangeDue? due,
    bool remind = false,
    TrashTodo? remove,
    EditTodo? edit,
  }) async {
    if (busy) return;
    final scope = IdentityRepository.receiptScope.value;
    Future<bool> valid() async =>
        await current() && scope == IdentityRepository.receiptScope.value;
    boardRevision++;
    final at = widget.clock().millisecondsSinceEpoch;
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (!await valid() || !mounted) return;
      if (selfDone) {
        await transitionRestock(widget.owner, item!, current, completed: at);
        receiptEpoch++;
        await load();
        return;
      }
      if (edit != null) {
        await editTitle(
          widget.owner,
          item!,
          edit.title,
          widget.verify,
          shared: true,
        );
      }
      if (local != null) {
        if (local.trim().isEmpty || board != null) return;
        await todoState(
          widget.owner,
          item!.id,
          'draft:${local.trim()}',
          widget.verify,
        );
        draft.clear();
      } else {
        if (to != null) {
          if (preview != null) {
            final live = await widget.repo.authenticated(
              (api, t) => api.todoBoard(t),
            );
            if (!await valid() ||
                preview != shiftRevision.value ||
                !live.people.any((p) => p.ref == to.ref && p.name == to.name) ||
                !(await todoRows(widget.owner)).contains(item) ||
                preview != shiftRevision.value) {
              throw StateError('stale');
            }
          }
          await todoState(
            widget.owner,
            item!.id,
            assignmentMarker(item, to),
            () async =>
                await valid() &&
                (preview == null || shiftRevision.value == preview),
          );
          if (!mounted || !await valid() || !mounted) return;
        }
        if (complete != null) {
          if (pending.containsKey(complete.requestId)) throw PendingStatus();
          final op = CompleteTodo(
            requestId: complete.requestId,
            revision: complete.revision,
            operatedMs: at,
            count: count,
            paid: paid,
            seenSenderMs: complete.senderMs,
            seenRecipientMs: complete.recipientMs,
          );
          pending = await statusQueue(
            widget.owner,
            id: op.requestId,
            insert: jsonEncode({...op.toJson(), 'undo': undo}),
            verify: current,
          );
        }
        if (!await valid()) return;
        final result = await widget.repo.authenticated((api, token) async {
          if (!await valid() || !mounted) throw StateError('identity');
          if (join != null) {
            return api.joinPurchase(
              JoinPurchase(
                requestId: join.requestId,
                revision: join.revision,
                local: const Uuid().v5(join.requestId, widget.owner),
              ),
              token,
            );
          }
          if (withdraw != null) {
            return api.trashTodo(
              TrashTodo(
                requestId: withdraw.requestId,
                revision: withdraw.revision,
                accepted: false,
                senderMs: 0,
                recipientMs: 0,
              ),
              token,
            );
          }
          if (purchase != null) {
            if (item != null) {
              final fresh = await api.todoBoard(token);
              if (fresh.items.any((r) => !r.incoming && r.todo == item.id) ||
                  fresh.deleted.any((d) => d.todo == item.id)) {
                return fresh;
              }
              if (!await valid() ||
                  !fresh.people.any(
                    (p) =>
                        p.ref == purchase.recipient &&
                        board!.people.any(
                          (old) => old.ref == p.ref && old.name == p.name,
                        ),
                  )) {
                throw StateError('recipient');
              }
              await transitionRestock(
                widget.owner,
                item,
                current,
                recipient: purchase.recipient,
              );
              receiptEpoch++;
              if (!await valid()) throw StateError('session');
            }
            try {
              return await api.sendTodo(purchase, token);
            } on ApiFailure catch (error) {
              if (item != null &&
                  item.state!.startsWith('restock:') &&
                  {'unavailable', 'invalid_input'}.contains(error.code)) {
                await rejectFirstHandoff(
                  widget.owner,
                  item,
                  purchase.recipient,
                  current,
                );
              }
              rethrow;
            }
          }
          if (remove != null) {
            if (!serverRecordsEnabled) {
              await rememberTrashDays(widget.owner, item!, days, widget.verify);
            }
            if (!mounted || !await widget.verify()) {
              throw StateError('identity');
            }
            return api.trashTodo(remove, token);
          }
          if (edit != null) return api.editTodo(edit, token);
          if (rotate != null) {
            return api.rotateTodo(
              AcceptTodo(
                requestId: rotate.requestId,
                revision: rotate.revision,
              ),
              token,
            );
          }
          if (pending.isNotEmpty &&
              due == null &&
              accept == null &&
              to == null) {
            var live = await api.todoBoard(token);
            for (final entry in pending.entries.toList()) {
              if (!await valid()) throw StateError('identity');
              final data = jsonDecode(entry.value) as Map<String, dynamic>;
              final op = CompleteTodo.fromJson(data);
              final reopen = data['undo'] == true;
              final row = live.items
                  .where((r) => r.requestId == entry.key && r.accepted)
                  .firstOrNull;
              if (row == null) {
                await discardStatus(entry.key, entry.value);
                continue;
              }
              if (row.revision != op.revision ||
                  reopen &&
                      (row.senderMs != op.seenSenderMs ||
                          row.recipientMs != op.seenRecipientMs)) {
                if (reopen &&
                    row.history.any(
                      (h) =>
                          h.revision == op.revision &&
                          h.reopenedMs == op.operatedMs &&
                          h.reopenedBySender != row.incoming,
                    )) {
                  await discardStatus(entry.key, entry.value);
                }
                continue;
              }
              live = await (reopen ? api.reopenTodo : api.completeTodo)(
                op,
                token,
              );
              if (!await valid()) throw StateError('identity');
              await discardStatus(entry.key, entry.value);
            }
            return live;
          }
          if (due != null) return api.changeDue(due, token);
          if (accept != null) {
            return api.acceptTodo(
              AcceptTodo(
                revision: accept.revision,
                requestId: accept.requestId,
              ),
              token,
            );
          }
          if (to != null) {
            if (item!.state?.startsWith('retry:') == true) {
              final latest = await api.todoBoard(token);
              if (!await valid() ||
                  latest.deleted.any((d) => d.todo == item.id) ||
                  latest.items.any((r) => !r.incoming && r.todo == item.id) ||
                  !latest.people.any(
                    (p) => p.ref == to.ref && p.name == to.name,
                  )) {
                return latest;
              }
            }
            if (preview != null) {
              final rows = await todoRows(widget.owner);
              if (!await valid() ||
                  preview != shiftRevision.value ||
                  !rows.any(
                    (r) =>
                        r.id == item.id &&
                        r.title == item.title &&
                        r.due == item.due &&
                        r.state == assignmentMarker(item, to) &&
                        r.mine == 0 &&
                        r.peer == 0,
                  )) {
                throw StateError('changed');
              }
            }
            return api.sendTodo(
              SendTodo(
                todo: item.id,
                title: item.title,
                dueMs: item.due,
                recipient: to.ref,
              ),
              token,
            );
          }
          return api.todoBoard(token);
        });
        if (!await valid()) return;
        await reconcileBoard(
          result,
          purchaseId: purchase == null ? null : item?.id,
          valid: valid,
          editedId: due == null ? null : item?.id,
          remind: remind,
        );
        if (edit != null &&
            result.items.any(
              (r) => r.requestId == edit.requestId && r.title == edit.title,
            )) {
          await editTitle(
            widget.owner,
            item!,
            edit.title,
            widget.verify,
            confirmed: true,
          );
        }
        if (!await valid()) return;
        board = result;
        boardFailed = false;
      }
      choosing = null;
      await load();
    } on PendingStatus {
      if (await valid()) {
        await load();
        if (mounted) setState(() => message = '请先核对或放弃这条待办的旧稿，再更改状态');
      }
    } catch (_) {
      if (mounted) await load();
      if (mounted) {
        setState(() {
          boardFailed = true;
          message = to == null ? '未能确认操作结果，请检查网络后重试' : '未能确认是否已指派，可用原申请重试';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> finish(TodoRow row, {bool undo = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      choosing = null;
      message = '';
    });
    try {
      if (undo) {
        await reopenLocal(
          widget.owner,
          row,
          widget.clock().millisecondsSinceEpoch,
          widget.verify,
        );
      } else {
        await markTodo(
          widget.owner,
          row.id,
          widget.clock().millisecondsSinceEpoch,
          widget.verify,
          expectedPast: row.past,
        );
        await cancelTodoReminder(widget.owner, row.id);
      }
      if (mounted) await load();
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          message = '更新失败，请重新打开待办';
        });
      }
    }
  }

  Widget purchaseCheck(AssignedTodo r, String label) {
    if (r.planned == 0) return check(r.title, label, () => change(complete: r));
    return PurchaseCheck(
      key: ValueKey((r.requestId, r.revision)),
      label: label,
      planned: r.planned,
      submit: busy || pending.containsKey(r.requestId)
          ? null
          : (count, paid) => change(complete: r, count: count, paid: paid),
    );
  }

  int receiptEpoch = 0;
  Widget purchaseHistory(AssignedTodo r) {
    String mark(String who, int ms, int count, int paid) =>
        '$who · ${time(ms)} · 数量 $count${paid == 0 ? '' : ' · 实付 ¥${((paid - 1) / 100).toStringAsFixed(2)}'}';
    return ExpansionTile(
      title: Text('已购 · ${r.title}'),
      subtitle: Text('负责人 · ${r.incoming ? '我' : r.name}'),
      children: [
        if (r.senderMs > 0)
          Text(
            mark(
              r.incoming ? r.name : '我',
              r.senderMs,
              r.senderCount,
              r.senderPaid,
            ),
          ),
        if (r.recipientMs > 0)
          Text(
            mark(
              r.incoming ? '我' : r.name,
              r.recipientMs,
              r.recipientCount,
              r.recipientPaid,
            ),
          ),
        if (purchaseDiffers(
          r.senderCount,
          r.recipientCount,
          r.senderPaid,
          r.recipientPaid,
        ))
          const Text('数量或实付不同，请核对双方记录'),
        const Text('仅标记已购。收货与付款另行登记。'),
        ReceiptPanel(
          key: ValueKey((
            widget.owner,
            r.requestId,
            r.revision,
            r.senderMs,
            r.recipientMs,
            board,
          )),
          row: r,
          owner: widget.owner,
          repo: widget.repo,
          verify: current,
          refresh: () => setState(() => receiptEpoch++),
        ),
      ],
    );
  }

  Widget check(String title, String status, VoidCallback action) => Tooltip(
    message: '完成 · $title',
    child: CheckboxListTile(
      value: false,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged: busy ? null : (_) => action(),
      title: Text(status, style: Leaf.title.copyWith(fontSize: 17)),
    ),
  );

  Widget card(List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );

  String time(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms)
          .toIso8601String()
          .substring(0, 19)
          .replaceFirst('T', ' ');
  Widget reopen(String title, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text('撤销完成 · $title'));
  Iterable<Widget> past(AssignedTodo r) sync* {
    String who(bool sender) => sender != r.incoming ? '我' : r.name;
    for (final h in r.history) {
      yield Text(
        [
          if (h.senderMs != 0) '${who(true)} 完成于 ${time(h.senderMs)}',
          if (h.recipientMs != 0) '${who(false)} 完成于 ${time(h.recipientMs)}',
          '${who(h.reopenedBySender)} 撤销于 ${time(h.reopenedMs)}',
        ].join(' · '),
      );
    }
  }

  List<Widget> history(
    String title,
    String responsible,
    int due,
    int mine,
    int peer,
    String name,
  ) {
    return [
      Text('$title · $responsible', style: Leaf.title.copyWith(fontSize: 17)),
      if (due != 0)
        Text('到期 · ${dueText(DateTime.fromMillisecondsSinceEpoch(due))}（本地时间）'),
      if (mine != 0) Text('完成人 · 我 · ${time(mine)}（本地时间）'),
      if (peer != 0) Text('完成人 · $name · ${time(peer)}（本地时间）'),
    ];
  }

  TodoRow? modifying;
  AssignedTodo? original;
  String value = '';
  Widget editor(TodoRow row, AssignedTodo? sent) {
    final pending = sent != null && !sent.accepted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('当前内容 · ${row.title}', style: Leaf.title),
        const SizedBox(height: 12),
        if (pending)
          const Text('仅自己可见。对方接受指派后，可以确认修改。')
        else if (sent != null)
          Text('保存后 ${sent.name} 可见'),
        const SizedBox(height: 16),
        TextFormField(
          initialValue: value,
          maxLength: 120,
          onChanged: (s) => setState(() => value = s),
          decoration: const InputDecoration(labelText: '修改待办内容'),
        ),
        TextButton(
          onPressed: () => setState(() => modifying = null),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: todoTitle(value) == null ? null : () => modify(row, sent),
          child: Text(pending ? '保存私密草稿' : '保存修改'),
        ),
      ],
    );
  }

  Future<void> modify(TodoRow row, AssignedTodo? sent) async {
    final title = todoTitle(value);
    if (title == null || busy || !mounted) return;
    setState(() => modifying = null);
    if (sent != null && sent.accepted) {
      return change(
        item: row,
        edit: EditTodo(
          requestId: sent.requestId,
          revision: sent.revision,
          title: title,
        ),
      );
    }
    setState(() => busy = true);
    try {
      await editTitle(
        widget.owner,
        row,
        title,
        widget.verify,
        shared: sent != null,
      );
    } catch (_) {
      if (mounted) setState(() => message = '修改失败，请重新核对');
    }
    if (mounted) await load();
  }

  // The surrounding diary can extend well below the shorter confirmation form.
  void openForm(VoidCallback select) {
    setState(select);
    if (inline || widget.detailId != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Scrollable.ensureVisible(context);
    });
  }

  String assignmentMarker(TodoRow row, Candidate to) =>
      'retry:${to.ref}:${jsonEncode([to.name, row.id, row.title, row.due])}';

  Future<void> invite(TodoRow row, Candidate person) async {
    final preview = shiftTasks.contains(row.title) ? shiftRevision.value : null;
    if (preview != null) {
      final confirmed = await sessionConfirmation(
        invalid: shiftRevision,
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('核对这一次代班'),
          content: Text(
            '${row.title}\n${dueLabel(row.due, widget.clock())}\n邀请 ${person.name}。对方可见发起人、任务、到期时间及双方完成情况。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认发送代班请求'),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !await current() ||
          preview != shiftRevision.value ||
          board?.people.any(
                (p) => p.ref == person.ref && p.name == person.name,
              ) !=
              true) {
        return;
      }
    }
    await change(item: row, to: person, preview: preview);
  }

  Future<void> previewHandoff(TodoRow row, Candidate person) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('核对采购邀请'),
        content: Text(
          '${row.title}\n邀请 ${person.name}\n对方可见我的身份和采购内容，不发送余量、位置或照片。接受前仍由我负责。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认发送采购邀请'),
          ),
        ],
      ),
    );
    if (ok != true ||
        !await current() ||
        board?.people.any(
              (p) => p.ref == person.ref && p.name == person.name,
            ) !=
            true) {
      return;
    }
    await change(
      item: row,
      purchase: SendTodo(
        todo: row.id,
        title: row.title,
        planned: int.parse(row.state!.split(':')[1]),
        recipient: person.ref,
      ),
    );
  }

  List<Widget> restockControls(TodoRow row, AssignedTodo? sent) {
    final sending = row.state!.startsWith('handoff:');
    return [
      Text(
        sending && sent == null
            ? '${row.title} · 负责人待核对'
            : '${row.title} · 负责人 · 我',
        style: Leaf.title,
      ),
      if (row.mine != 0)
        Text('已购 · 我 · ${time(row.mine)}')
      else if (sent != null) ...[
        Text('待接受 · ${sent.name}'),
        TextButton(
          onPressed: busy ? null : () => change(withdraw: sent),
          child: const Text('撤回邀请，保留本人待办'),
        ),
      ] else ...[
        if (!sending)
          TextButton(
            onPressed: busy ? null : () => change(item: row, selfDone: true),
            child: const Text('我已购（不记账、不入库）'),
          )
        else
          const Text('发送结果待核对，请刷新指派查看原单。未查到时仅可重试原邀请。'),
        if (board == null) const Text('邀请家人前请开启本次指派同步'),
        for (final p in board?.people ?? <Candidate>[])
          if (!sending || row.state!.split(':').last == p.ref)
            TextButton(
              onPressed: busy ? null : () => previewHandoff(row, p),
              child: Text('预览邀请 · ${p.name}'),
            ),
      ],
    ];
  }

  ({List<Widget> body, Widget? actions}) controls(
    TodoRow row, {
    bool detail = false,
  }) {
    final sent = board?.items
        .where((r) => !r.incoming && r.todo == row.id)
        .firstOrNull;
    final state = row.state;
    if (state?.startsWith('restock:') == true ||
        state?.startsWith('handoff:') == true) {
      return (body: restockControls(row, sent), actions: null);
    }
    final target = board?.people
        .where((p) => state?.split(':').take(2).join(':') == 'retry:${p.ref}')
        .firstOrNull;
    final retry = target != null && state == assignmentMarker(row, target)
        ? target
        : null;
    final editable = state == null || state.startsWith('draft:');
    final status = sent == null
        ? state == null
              ? '未指派'
              : editable
              ? '待发送草稿 · ${state.substring(6)}'
              : board == null
              ? '指派结果待核对，请检查网络'
              : target == null
              ? '申请暂不可见，已停止，请核对资格'
              : retry == null
              ? '确认信息已变化，请重新预览'
              : '尚未查到，核对内容和负责人后可重试'
        : sent.accepted
        ? '负责人 · ${sent.name}'
        : '待确认 · ${sent.name}';
    void edit() => openForm(() {
      modifying = row;
      original = sent;
      value = privateDrafts[row.id] ?? row.title;
    });
    void remove() => openForm(() {
      days = 30;
      deleting = (row: row, sent: sent, status: status);
    });
    void assign() => setState(() {
      draft.clear();
      choosing = choosing == row.id ? null : row.id;
    });
    final done = row.mine != 0 || row.peer != 0;
    final canRename =
        (sent?.planned ?? 0) == 0 && !shiftTasks.contains(row.title);
    final actions = detail && (editable || sent != null)
        ? Row(
            children: [
              if (!done && sent == null && editable)
                recordAction(
                  choosing == row.id ? '取消指派' : '指派负责人',
                  assign,
                  locked: busy,
                ),
              if (canRename)
                RecordLink.edit(
                  identity: (widget.owner, row.id),
                  locked: busy,
                  page: () => editPage(row, sent),
                  onClosed: () => editingTask = false,
                ),
              recordAction('删除记录', remove, locked: busy, danger: true),
            ],
          )
        : null;
    final modifications = <Widget>[
      if (privateDrafts[row.id] case final String text)
        Text('私密草稿 · $text（未确认，请核对后再保存）', style: Leaf.caption),
      if (!detail && (editable || sent != null))
        Wrap(
          alignment: WrapAlignment.end,
          children: [
            if (canRename)
              IconButton(
                tooltip: '修改内容 · ${row.title}',
                onPressed: busy ? null : edit,
                icon: const Icon(Icons.edit_outlined, size: 21),
              ),
            IconButton(
              tooltip: '删除待办 · ${row.title}',
              color: Leaf.clay,
              onPressed: busy ? null : remove,
              icon: const Icon(Icons.delete_outline_rounded, size: 22),
            ),
          ],
        ),
    ];
    final records = [
      if (sent != null) ...past(sent),
      for (final entry in row.past.split(';').where((e) => e.isNotEmpty))
        Text(
          '我 完成于 ${time(int.parse(entry.split(',').first))} · 我 撤销于 ${time(int.parse(entry.split(',').last))}',
        ),
    ];
    if (done) {
      return (
        actions: actions,
        body: <Widget>[
          ...records,
          if (sent != null && sent.planned > 0)
            purchaseHistory(sent)
          else
            ...history(
              detail ? "已完成" : row.title,
              state == null || editable
                  ? '未指派'
                  : '负责人 · ${sent?.name ?? "对方（待核对）"}',
              detail ? 0 : row.due,
              row.mine,
              row.peer,
              sent?.name ?? '对方',
            ),
          if (editable)
            reopen(row.title, () => finish(row, undo: true))
          else if (sent?.accepted == true)
            reopen(row.title, () => change(complete: sent, undo: true)),
          ...modifications,
        ],
      );
    }
    final label = detail ? '待完成 · $status' : '${row.title} · $status';
    return (
      actions: actions,
      body: <Widget>[
        if (editable)
          check(row.title, label, () => finish(row))
        else if (sent?.accepted == true)
          purchaseCheck(sent!, label)
        else
          Text(label, style: Leaf.title.copyWith(fontSize: 17)),
        if (sent != null && sent.planned > 0)
          TextButton(
            onPressed: busy ? null : () => change(join: sent),
            child: const Text('加入同一采购单'),
          ),
        ...records,
        if (!detail)
          Text(
            dueLabel(sent?.dueMs ?? row.due, widget.clock()),
            style: Leaf.caption,
          ),
        if (sent == null && !editable) const Text('上次记录，联网核对后可改期'),
        if (detail && hasReminder(row))
          const Text('已开启到时提醒', style: Leaf.caption),
        if ((!detail || !canRename) && (editable || sent != null))
          TextButton.icon(
            onPressed: busy ? null : () => editTiming(row, sent),
            icon: Icon(
              hasReminder(row)
                  ? Icons.notifications_active_outlined
                  : Icons.schedule_rounded,
              size: 18,
            ),
            label: Text(hasReminder(row) ? '已开启到时提醒 · 修改' : '设定到期时间'),
          ),
        if (sent == null && retry == null && target != null) ...[
          Text(
            '重新预览 · ${row.title} · ${dueLabel(row.due, widget.clock())} · ${target.name}',
          ),
          TextButton(
            onPressed: busy ? null : () => invite(row, target),
            child: const Text('重新确认原负责人和内容'),
          ),
        ],
        if (sent == null && retry != null)
          TextButton(
            onPressed: busy ? null : () => invite(row, retry),
            child: Text('重试原申请给 ${retry.name}'),
          ),
        if (!detail && sent == null && editable)
          TextButton(
            onPressed: busy ? null : assign,
            child: const Text('指派负责人'),
          ),
        if (choosing == row.id && board == null) ...[
          TextField(
            controller: draft,
            maxLength: 48,
            decoration: const InputDecoration(labelText: '拟指派给谁'),
          ),
          TextButton(
            onPressed: busy ? null : () => change(item: row, local: draft.text),
            child: const Text('保存待发送草稿'),
          ),
        ],
        if (choosing == row.id && board != null) ...[
          if (board!.people.isEmpty) const Text('暂无符合条件的家庭成员'),
          for (final person in board!.people)
            TextButton(
              onPressed: busy ? null : () => invite(row, person),
              child: Text('发送申请给 ${person.name}'),
            ),
        ],
        ...modifications,
      ],
    );
  }

  Widget taskDetail(TodoRow item) {
    final parts = controls(item, detail: true);
    final due =
        board?.items
            .where((r) => !r.incoming && r.todo == item.id)
            .firstOrNull
            ?.dueMs ??
        item.due;
    return RecordPage(
      kind: MomentKind.todo,
      title: item.title,
      date: item.mine != 0 || item.peer != 0
          ? (due == 0
                ? null
                : '到期 · ${dueText(DateTime.fromMillisecondsSinceEpoch(due))}')
          : dueLabel(due, widget.clock()),
      actions: deleting == null && modifying == null ? parts.actions : null,
      shared: remoteTodo(item),
      visibility: remoteTodo(item) ? '指派给家人' : '仅自己可见',
      children: [
        if (message.isNotEmpty) Text(message, style: Leaf.caption),
        if (notificationWarning != null && hasReminder(item))
          Text(notificationWarning!, style: Leaf.caption),
        if (message == todoPermissionIssue ||
            (notificationWarning != null && hasReminder(item)))
          TextButton(onPressed: goToSettings, child: const Text('去设置')),
        if (deleting != null)
          deletion(deleting!.row, deleting!.sent, deleting!.status)
        else if (modifying != null)
          editor(modifying!, original)
        else
          ...parts.body,
      ],
    );
  }

  Widget assignedTask(AssignedTodo entry, List<Widget> children) {
    if (!inline) return card(children);
    final due = entry.dueMs == 0
        ? null
        : dueText(DateTime.fromMillisecondsSinceEpoch(entry.dueMs));
    return RecordLink(
      key: ValueKey(('assigned', entry.requestId)),
      row: (open) => MomentRow(
        kind: MomentKind.todo,
        title: entry.title,
        shared: true,
        meta: entry.accepted ? due?.substring(11) : '待确认',
        done: entry.senderMs != 0 || entry.recipientMs != 0,
        onTap: busy ? null : open,
      ),
      detail: (_) => RecordPage(
        kind: MomentKind.todo,
        title: entry.title,
        date: due,
        shared: true,
        visibility: '来自 ${entry.name}',
        children: children,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.composing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (message.isNotEmpty)
            Semantics(
              liveRegion: true,
              child: Text(message, style: const TextStyle(color: Leaf.clay)),
            ),
          if (busy && !saving)
            if (message.isEmpty)
              const LinearProgressIndicator()
            else
              TextButton(onPressed: load, child: const Text('重新读取待办'))
          else
            TaskComposer(
              key: _composer,
              embedded: true,
              onVoice: serverRecordsEnabled ? _voiceTitle : null,
              initialDate: day,
              clock: widget.clock,
              onSave: saveTask,
            ),
        ],
      );
    }
    if (widget.detailId case final id?) {
      final item = items.where((row) => row.id == id).firstOrNull;
      if (item == null) {
        return RecordStatus(
          MomentKind.todo,
          message: message.isNotEmpty
              ? message
              : busy
              ? null
              : '待办已移除',
        );
      }
      return taskDetail(item);
    }
    return taskList();
  }

  Widget taskList() => !inline && deleting != null
      ? Surface(
          child: deletion(deleting!.row, deleting!.sent, deleting!.status),
        )
      : !inline && modifying != null
      ? Surface(child: editor(modifying!, original))
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!inline)
              Align(
                alignment: Alignment.centerLeft,
                child: RecordDateFilter(
                  date: day,
                  onPick: busy ? null : pickDay,
                ),
              ),
            const SizedBox(height: 12),
            const Text('待完成', style: Leaf.title),
            if (serverRecordsEnabled) WeekendLink(widget.repo, widget.owner),
            if (serverRecordsEnabled) ReadingLink(widget.repo, widget.owner),
            if (serverRecordsEnabled) PrivacyLink(widget.repo, widget.owner),
            if (serverRecordsEnabled) AllowanceLink(widget.repo, widget.owner),
            if (serverRecordsEnabled) PickupLink(widget.repo, widget.owner),
            if (serverRecordsEnabled) EnrollmentLink(widget.repo, widget.owner),
            if (message.isNotEmpty) Text(message),
            if (message == todoPermissionIssue ||
                (notificationWarning != null && items.any(hasReminder))) ...[
              if (message != todoPermissionIssue)
                Text(notificationWarning!, style: Leaf.caption),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.settings_outlined, size: 18),
                  onPressed: goToSettings,
                  label: const Text('去设置'),
                ),
              ),
            ],
            if (pending.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : () => change(),
                  child: const Text('核对上次操作'),
                ),
              ),
            for (final e in pending.entries)
              ListTile(
                title: Text(
                  "待核对 · ${jsonDecode(e.value)['undo'] == true ? '撤销' : '完成'} · ${time(jsonDecode(e.value)['operatedMs'])}",
                ),
                subtitle: Text(
                  board?.items
                          .where((r) => r.requestId == e.key)
                          .firstOrNull
                          ?.title ??
                      '待确认服务器上的最新状态',
                ),
                trailing: TextButton(
                  onPressed: busy ? null : () => discardStatus(e.key, e.value),
                  child: const Text('放弃草稿'),
                ),
              ),
            for (final r in board?.items ?? <AssignedTodo>[])
              if (_incomingVisible(r) && r.senderMs == 0 && r.recipientMs == 0)
                assignedTask(r, [
                  ...past(r),
                  if (r.accepted)
                    purchaseCheck(r, '${r.title} · 来自 ${r.name} · 负责人 · 我')
                  else
                    Text(
                      '${r.title} · 来自 ${r.name} · 待确认',
                      style: Leaf.title.copyWith(fontSize: 17),
                    ),
                  Text(dueLabel(r.dueMs, widget.clock()), style: Leaf.caption),
                  if (!r.accepted)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => r.planned > 0
                                ? change(join: r)
                                : change(accept: r),
                      child: Text(r.planned > 0 ? '接受并加入采购单' : '接受指派'),
                    ),
                ]),
            for (final item in items)
              if (_onTaskDay(item) && item.mine == 0 && item.peer == 0)
                taskCard(item),
            if (items.any(
                  (r) => _onTaskDay(r) && (r.mine != 0 || r.peer != 0),
                ) ||
                board?.items.any(
                      (r) =>
                          _incomingVisible(r) &&
                          (r.senderMs != 0 || r.recipientMs != 0),
                    ) ==
                    true)
              const Padding(
                padding: EdgeInsets.only(top: 20),
                child: Text('已完成', style: Leaf.title),
              ),
            for (final r in board?.items ?? <AssignedTodo>[])
              if (_incomingVisible(r) &&
                  (r.senderMs != 0 || r.recipientMs != 0))
                assignedTask(r, [
                  ...past(r),
                  if (r.planned > 0)
                    purchaseHistory(r)
                  else
                    ...history(
                      '${r.title} · 来自 ${r.name}',
                      '负责人 · 我',
                      r.dueMs,
                      r.recipientMs,
                      r.senderMs,
                      r.name,
                    ),
                  if (!r.hasNext && r.planned == 0) ...[
                    const Text('下一轮只沿用标题，需对方重新确认。不会记账或下单。'),
                    TextButton(
                      onPressed: busy || pending.containsKey(r.requestId)
                          ? null
                          : () => change(rotate: r),
                      child: Text('下一轮交给 ${r.name}'),
                    ),
                  ],
                  reopen(r.title, () => change(complete: r, undo: true)),
                ]),
            for (final item in items)
              if (_onTaskDay(item) && (item.mine != 0 || item.peer != 0))
                if (inline) taskCard(item) else card(controls(item).body),
            if (!busy &&
                !items.any((r) => _onTaskDay(r)) &&
                !(board?.items.any((r) => _incomingVisible(r)) ?? false))
              Padding(
                padding: const EdgeInsets.all(22),
                child: Center(
                  child: Text(
                    widget.query.isNotEmpty
                        ? '没有匹配的待办'
                        : allDays
                        ? '还没有待办'
                        : '这一天没有待办',
                    style: Leaf.caption,
                  ),
                ),
              ),
            if (!inline) ...[
              const SizedBox(height: 22),
              ListenableBuilder(
                listenable: Listenable.merge([
                  IdentityRepository.sessionRevision,
                  IdentityRepository.receiptScope,
                ]),
                builder: (_, child) {
                  if (session != IdentityRepository.sessionRevision.value) {
                    return const SizedBox.shrink();
                  }
                  final epoch = bagEpoch;
                  return HospitalBag(
                    widget.owner,
                    widget.repo,
                    () async =>
                        epoch == bagEpoch &&
                        await current() &&
                        epoch == bagEpoch,
                    load,
                    key: ValueKey((
                      widget.owner,
                      epoch,
                      IdentityRepository.receiptScope.value,
                    )),
                  );
                },
              ),
              Inventory(
                key: ValueKey(('inventory', widget.owner)),
                board: board,
                receiptEpoch: receiptEpoch,
                reload: load,
                invite: busy ? null : (p) => change(purchase: p),
                repo: widget.repo,
                owner: widget.owner,
              ),
              ReviewLink(widget.repo),
              CardLink(widget.repo, widget.owner),
              Expenses(
                key: ValueKey(widget.owner),
                repo: widget.repo,
                owner: widget.owner,
              ),
              Surface(
                padding: 4,
                child: ExpansionTile(
                  key: PageStorageKey((widget.owner, 'familyCalendar')),
                  title: const Text('家庭日程与指派'),
                  leading: const Icon(Icons.people_outline_rounded),
                  childrenPadding: const EdgeInsets.all(10),
                  children: [
                    TodaySources(
                      key: ValueKey('today-$todayEpoch'),
                      onOpen: () => setState(() => calendarEpoch++),
                      repo: widget.repo,
                      verify: widget.verify,
                    ),
                    PageStorage(
                      bucket: calendarStorage,
                      child: SharedCalendar(
                        key: ValueKey('calendar-$calendarEpoch'),
                        onOpen: () => setState(() => todayEpoch++),
                        onScopeChange: () => setState(() => bagEpoch++),
                        repo: widget.repo,
                        verify: widget.verify,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      '仅同步指派申请。发送后对方可见待办标题、到期时间和双方完成记录，接受不会授予设备权限。',
                      style: Leaf.caption,
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              boardRevision++;
                              if (board != null) {
                                board = null;
                                choosing = null;
                              } else {
                                change();
                              }
                            }),
                      child: Text(board == null ? '开启本次指派同步' : '关闭指派同步'),
                    ),
                    if (board != null)
                      TextButton(
                        onPressed: busy ? null : () => change(),
                        child: const Text('刷新指派'),
                      ),
                  ],
                ),
              ),
            ],
            if (boardFailed)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : refreshBoard,
                  child: const Text('重新读取家人待办'),
                ),
              ),
            const SizedBox(height: 20),
            if (!serverRecordsEnabled && bin.isNotEmpty)
              ExpansionTile(
                title: Text('待办回收站（${bin.length}）'),
                children: [
                  for (final r in bin)
                    TrashTile(
                      key: ValueKey(r.id),
                      end: DateTime.fromMillisecondsSinceEpoch(trashEnd(r)),
                      title: r.title,
                      subtitle: '回收站到期 · ${time(trashEnd(r))}（本地时间）',
                      restore: '恢复为私人',
                      expired: load,
                      onAction: busy ? null : (reason) => recover(r, reason),
                    ),
                ],
              ),
          ],
        );
}

bool purchaseDiffers(int a, int b, int x, int y) =>
    a > 0 && b > 0 && (a != b || (x > 0 && y > 0 && x != y));

class PurchaseCheck extends StatefulWidget {
  const PurchaseCheck({
    super.key,
    required this.label,
    required this.planned,
    required this.submit,
  });
  final String label;
  final int planned;
  final void Function(int, int)? submit;
  @override
  State<PurchaseCheck> createState() => _PurchaseCheckState();
}

class _PurchaseCheckState extends State<PurchaseCheck> {
  String quantity = '', paid = '';
  @override
  Widget build(BuildContext context) {
    final n = quantity.isEmpty ? widget.planned : itemQuantity(quantity);
    final cents = paid.isEmpty ? -1 : unitCents(paid);
    return Column(
      children: [
        Text('待买 · ${widget.label}'),
        TextField(
          key: const ValueKey('actual'),
          decoration: InputDecoration(labelText: '实际数量（默认 ${widget.planned}）'),
          onChanged: (v) => setState(() => quantity = v),
        ),
        TextField(
          key: const ValueKey('paid'),
          decoration: const InputDecoration(labelText: '实付元（选填，仅双方可见）'),
          onChanged: (v) => setState(() => paid = v),
        ),
        if (n == null || cents == null) const Text('请输入正整数数量和最多两位小数的非负金额'),
        CheckboxListTile(
          value: false,
          title: const Text('标记已购'),
          subtitle: const Text('双方可见数量和填写的实付。不记账、不入库、不下单。'),
          onChanged: widget.submit == null || n == null || cents == null
              ? null
              : (_) => widget.submit!(n, cents + 1),
        ),
      ],
    );
  }
}
