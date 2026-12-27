import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'identity/data/identity_repository.dart';
import 'reminders.dart' show alerts, todoReminderKey;

int courseDue(String slot) =>
    DateTime.parse('${slot.replaceFirst(' ', 'T')}:00+08:00')
        .subtract(const Duration(minutes: 15))
        .millisecondsSinceEpoch;

String courseKey(String owner, ScheduledSlot s) =>
    todoReminderKey(owner, 'course/${s.course}/${s.slot}');

Future<Map<String, int>> coursePending() async =>
    await alerts.invokeMapMethod<String, int>('courseReminders') ?? {};

Future<bool> setCourse(String id, int due) async =>
    await alerts.invokeMethod<bool>('setCourse', {'id': id, 'dueMs': due}) ==
    true;

class CourseSchedule extends StatefulWidget {
  const CourseSchedule(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<CourseSchedule> createState() => _CourseState();
}

typedef _Write = Future<void> Function(ApiClient, String);

class _CourseState extends State<CourseSchedule> with WidgetsBindingObserver {
  final title = TextEditingController(),
      first = TextEditingController(),
      end = TextEditingController(),
      reason = TextEditingController();
  final revision = IdentityRepository.sessionRevision.value;
  bool get valid =>
      mounted && revision == IdentityRepository.sessionRevision.value;
  String course = '', message = '', correcting = '';
  Timetable? data;
  bool busy = false, refreshNeeded = false;
  _Write? retry;
  Map<String, int> pending = {};
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(expire);
    sync();
  }

  void expire() {
    if (mounted) {
      setState(() {
        data = null;
        retry = null;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!valid) return;
    if (state == AppLifecycleState.resumed) {
      if (busy) {
        refreshNeeded = true;
      } else {
        sync();
      }
    } else if (state == AppLifecycleState.paused) {
      setState(() => data = null);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(expire);
    for (final c in [title, first, end, reason]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> reminders(Timetable table, bool ask) async {
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final desired = {
        for (final s in table.slots)
          if (s.alert && courseDue(s.slot) > now)
            courseKey(widget.owner, s): courseDue(s.slot),
      };
      // A deferred alarm may remain registered past its nominal due time.
      final registered =
          await alerts.invokeMapMethod<String, int>('courseRegistrations') ??
          {};
      final old = await coursePending();
      if (!valid) return;
      for (final key in registered.keys.where((k) => !desired.containsKey(k))) {
        if (!valid) return;
        await setCourse(key, 0);
      }
      if (desired.isNotEmpty) {
        var allowed = await alerts.invokeMethod<bool>('authorized') == true;
        if (!allowed && ask && valid) {
          allowed = await alerts.invokeMethod<bool>('request') == true;
        }
        for (final e in desired.entries) {
          if (!valid) return;
          if (!allowed || old[e.key] != e.value) {
            await setCourse(e.key, allowed ? e.value : 0);
            if (revision != IdentityRepository.sessionRevision.value) {
              await setCourse(e.key, 0);
              return;
            }
          }
        }
        if (!allowed) message = '未获通知权限，请在系统设置中允许后刷新';
      }
      pending = await coursePending();
      if (desired.entries.any((e) => pending[e.key] != e.value) &&
          message.isEmpty) {
        message = '请核对系统通知权限与提醒渠道，本机未能安排全部提醒';
      }
      if (pending.keys.any((k) => !desired.containsKey(k))) {
        message = '旧提醒可能仍在，请刷新核对';
      }
    } catch (_) {
      message = '未能核对本机提醒，请刷新重试';
    }
  }

  Future<void> sync([_Write? write, bool ask = false]) async {
    if (busy || !valid) return;
    setState(() {
      busy = true;
      message = '';
      pending = {};
      data = null;
    });
    try {
      if (write != null) {
        retry = write;
        await widget.repo.authenticatedOwner(widget.owner, write);
        if (!valid) return;
        retry = null;
        correcting = '';
        reason.clear();
      }
      final result = await widget.repo.authenticatedOwner(
        widget.owner,
        (a, t) => a.timetable(t),
      );
      if (!valid) return;
      if (!result.packs.any((p) => p.course == course)) course = '';
      await reminders(result, ask);
      if (valid) data = result;
    } on ApiFailure catch (e) {
      if (!valid) return;
      message = switch (e.code) {
        'lesson_empty' => '余次已用完，未确认出席',
        'lesson_conflict' => '同场已有安排、已取消或已更正，请刷新核对',
        'lesson_unavailable' => '课包不可用，请刷新核对权限',
        'network' => '连接中断，请重试核对结果',
        _ => '请核对日期、开课时间和权限，未来课程不能确认出席',
      };
      if (e.code != 'network') retry = null;
    } finally {
      if (valid) {
        setState(() => busy = false);
        if (refreshNeeded) {
          refreshNeeded = false;
          sync();
        }
      }
    }
  }

  void add() {
    final body = Semester(
      operation: const Uuid().v4(),
      course: course,
      title: title.text.trim(),
      first: first.text.trim(),
      end: end.text.trim(),
    );
    sync((a, t) => a.addSemester(body, t));
  }

  void change(ScheduledSlot s, String action) {
    final body = ScheduleChange(
      operation: const Uuid().v4(),
      course: s.course,
      slot: s.slot,
      action: action,
    );
    sync((a, t) => a.changeSchedule(body, t), action == 'on');
  }

  Widget field(TextEditingController c, String label) => TextField(
    controller: c,
    decoration: InputDecoration(labelText: label),
  );
  Widget slot(ScheduledSlot s) {
    final key = courseKey(widget.owner, s);
    final due = courseDue(s.slot);
    final linked = s.course.isNotEmpty;
    final state = const {
      'planned': '计划中',
      'attended': '已出席',
      'cancelled': '计划已取消',
      'undone': '出席已撤销',
    }[s.state];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${s.title} · $state'),
            Text('${s.slot} · 学期至 ${s.end}'),
            Text(
              linked
                  ? '共同课包 ${s.course.substring(0, 8)} · 余 ${data!.packs.firstWhere((p) => p.course == s.course).remaining} 次'
                  : '个人课表 · 不扣次',
            ),
            if (s.state == 'planned') ...[
              if (s.alert)
                Text(pending[key] == due ? '本机已安排课前提醒' : '本机未安排或提醒时间已过'),
              Wrap(
                children: [
                  if (s.alert || due > DateTime.now().millisecondsSinceEpoch)
                    TextButton(
                      onPressed: () => change(s, s.alert ? 'off' : 'on'),
                      child: Text(s.alert ? '关闭提醒' : '课前提醒'),
                    ),
                  TextButton(
                    onPressed: () => change(s, 'cancel'),
                    child: const Text('取消计划'),
                  ),
                  TextButton(
                    onPressed: () => change(s, 'attend'),
                    child: Text(linked ? '确认出席并核销一次' : '确认出席'),
                  ),
                ],
              ),
            ],
            if (s.state == 'attended') ...[
              TextButton(
                onPressed: () => linked
                    ? setState(() {
                        correcting = key;
                        reason.clear();
                      })
                    : change(s, 'undo'),
                child: const Text('撤销出席'),
              ),
              if (correcting == key) ...[
                field(reason, '更正原因'),
                TextButton(
                  onPressed: () {
                    final body = LessonUndo(
                      course: s.course,
                      slot: s.slot,
                      reason: reason.text.trim(),
                    );
                    sync((a, t) => a.undoLesson(body, t));
                  },
                  child: const Text('确认恢复一次'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!valid) return const Scaffold(body: Center(child: Text('账号已变更，请重新进入')));
    return Scaffold(
      appBar: AppBar(
        title: const Text('课程与课次'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => sync(),
            icon: const Icon(Icons.refresh),
            tooltip: '刷新课表',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (busy) const LinearProgressIndicator(),
            if (message.isNotEmpty) Text(message),
            if (!busy && retry != null)
              TextButton(
                onPressed: () => sync(retry),
                child: const Text('原请求重试'),
              ),
            if (data != null) ...[
              const Text('每周同一时间上课，含首日和截止日，最长 366 天间隔。时间均为北京时间。'),
              field(title, '课程名称'),
              field(first, '首课 YYYY-MM-DD HH:mm'),
              field(end, '学期截止 YYYY-MM-DD'),
              Wrap(
                children: [
                  ChoiceChip(
                    label: const Text('仅自己'),
                    selected: course.isEmpty,
                    onSelected: (_) => setState(() => course = ''),
                  ),
                  for (final p in data!.packs)
                    ChoiceChip(
                      label: Text(
                        '课包 ${p.course.substring(0, 8)} · 余 ${p.remaining} 次',
                      ),
                      selected: course == p.course,
                      onSelected: (_) => setState(() => course = p.course),
                    ),
                ],
              ),
              if (course.isNotEmpty) const Text('课名与时间对课包双方可见。取消或撤销后同场不能再扣。'),
              FilledButton(onPressed: add, child: const Text('按周排课')),
              const Text('提醒提前 15 分钟，系统可能延迟。其他设备需打开课表刷新才能同步安排和取消。'),
              if (data!.slots.isEmpty) const Text('暂无课程'),
              for (final s in data!.slots) slot(s),
            ],
          ],
        ),
      ),
    );
  }
}
