import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'care/data/shift_watch.dart';
import 'identity/data/identity_repository.dart';

import 'sleep_totals.dart';
import 'soothing.dart';

class SleepPage extends StatefulWidget {
  const SleepPage(
    this.repo,
    this.target,
    this.label, {
    super.key,
    this.write = true,
    this.endsAt,
  });
  final IdentityRepository repo;
  final String target, label;
  final bool write;
  final DateTime? endsAt;
  @override
  State<SleepPage> createState() => _SleepState();
}

class _SleepState extends State<SleepPage> with WidgetsBindingObserver {
  late final String originalTarget;
  SleepDraft? draft;
  List<FinishedSleep> history = [];
  final nightStart = TextEditingController();
  final nightEnd = TextEditingController();
  String? editing;
  void clearInputs() {
    resetNight();
    wakeTime.clear();
  }

  void resetNight() {
    editing = null;
    nightStart.clear();
    nightEnd.clear();
  }

  final wakeTime = TextEditingController();
  SleepEntry? current;
  String? pausedSleep;
  String message = '';
  bool verified = false, offline = false;
  Timer? expiry;
  ShiftWatch? watch;
  int generation = 0;
  bool busy = false, closed = false;
  final revision = IdentityRepository.sessionRevision.value;
  final scope = IdentityRepository.receiptScope.value;
  bool get live =>
      mounted &&
      !closed &&
      widget.target == originalTarget &&
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value &&
      !(widget.endsAt?.isBefore(DateTime.now()) ?? false);

  @override
  void initState() {
    super.initState();
    originalTarget = widget.target;
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(close);
    IdentityRepository.receiptScope.addListener(close);
    final end = widget.endsAt;
    watch = ShiftWatch(
      () => live && !busy && (ModalRoute.of(context)?.isCurrent ?? false),
      (epoch) async {
        await widget.repo.authenticated((api, token) async {
          if (!watch!.accepts(epoch)) return;
          final data = await api.sleepCurrent(
            FeedScope(target: widget.target),
            token,
          );
          if (!watch!.accepts(epoch)) return;
          final first = watch!.last == null;
          final saved = first
              ? await widget.repo.sleepDraft(widget.target, revision)
              : null;
          if (!watch!.accepts(epoch)) return;
          setState(() {
            if (first) draft = saved;
            if (watch!.stale) message = draft == null ? '' : '请先核对草稿和历史，不会自动补交';
            final next = data.items.firstOrNull;
            if ((current?.sleepId ?? pausedSleep) != next?.sleepId) {
              generation++;
              clearInputs();
            }
            current = next;
            pausedSleep = null;
            history = data.history;
            verified = true;
            offline = false;
            sync(notify: true);
          });
        });
      },
      close,
      () => setState(() {
        pausedSleep ??= current?.sleepId;
        current = null;
        history = [];
        verified = false;
        offline = true;
        message = '';
      }),
    );
    if (end != null) expiry = Timer(end.difference(DateTime.now()), close);
    run('load');
  }

  void sync({bool notify = false}) => watch!.sync([
    if (current != null) 'start:${current!.sleepId}',
    if (current != null && current!.notes.isNotEmpty)
      'night:${current!.sleepId}:${current!.notes.length}',
    for (final row in history) ...[
      if (row.notes.isNotEmpty) 'night:${row.sleepId}:${row.notes.length}',
      'start:${row.sleepId}',
      'end:${row.sleepId}',
    ],
  ], notify: notify);

  void close() {
    watch?.cancel();
    if (!mounted || closed) return;
    setState(() => closed = true);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      close();
    }
  }

  @override
  void dispose() {
    nightStart.dispose();
    nightEnd.dispose();
    wakeTime.dispose();
    watch?.cancel();
    expiry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(close);
    IdentityRepository.receiptScope.removeListener(close);
    super.dispose();
  }

  Future<void> run(String action, [int? origin]) async {
    if (!live || busy || (origin != null && origin != generation)) return;
    setState(() {
      generation++;
      watch!.invalidate();
      busy = true;
      message = '';
    });
    try {
      await widget.repo.authenticated((api, token) async {
        if (!live) return;
        if (action == 'load') {
          final state = await api.sleepCurrent(
            FeedScope(target: widget.target),
            token,
          );
          if (!live) return;
          final saved = await widget.repo.sleepDraft(widget.target, revision);
          if (!live) return;
          current = state.items.firstOrNull;
          history = state.history;
          sync();
          if (pausedSleep == null || pausedSleep != current?.sleepId) {
            clearInputs();
          }
          pausedSleep = null;
          draft = saved;
          verified = true;
          offline = false;
          return;
        }
        if (action == 'discard') {
          await widget.repo.sleepDraft(
            widget.target,
            revision,
            remove: draft!.requestId,
          );
          draft = null;
          return;
        }
        final waking = action == 'wake';
        final now = widget.repo.sleepNow();
        DateTime? time = now;
        if (waking && wakeTime.text.trim().isNotEmpty) {
          final raw = wakeTime.text.trim();
          time = DateTime.tryParse(raw);
          if (time == null ||
              time.toString().split('.').first != raw ||
              time.isAfter(now)) {
            message = '请核对醒来日期和时间，不能晚于现在';
            return;
          }
        }
        if (waking && time.isBefore(DateTime.parse(current!.occurred))) {
          message = '醒来早于入睡，请核对日期和时间';
          return;
        }
        DateTime? resumed;
        if (action == 'night') {
          final raw = nightStart.text.trim();
          final back = nightEnd.text.trim();
          time = DateTime.tryParse(raw);
          resumed = DateTime.tryParse(back);
          if (time == null ||
              resumed == null ||
              time.toString().split('.').first != raw ||
              resumed.toString().split('.').first != back ||
              !time.isBefore(resumed) ||
              resumed.isAfter(now)) {
            message = '请核对夜醒与再次入睡时间，不能晚于现在';
            return;
          }
        }
        final body =
            draft ??
            SleepDraft(
              SleepRequest(
                target: widget.target,
                occurred: time.toUtc().toIso8601String(),
                requestId: const Uuid().v4(),
              ),
              waking
                  ? current!.sleepId
                  : resumed != null
                  ? editing
                  : null,
              resumed?.toUtc().toIso8601String(),
            );
        if (body.request.target != originalTarget) {
          throw const ApiFailure('draft_changed');
        }
        if (draft == null) {
          await widget.repo.sleepDraft(widget.target, revision, save: body);
          if (!live) return;
          draft = body;
        }
        if (!verified) {
          message = '已暂存本机，请联网核权';
          return;
        }
        await api.sleepCurrent(FeedScope(target: widget.target), token);
        if (!live) return;
        final pending = await widget.repo.sleepDraft(originalTarget, revision);
        if (!live || pending?.requestId != body.requestId) {
          throw const ApiFailure('draft_changed');
        }
        final id = body.sleepId;
        final result = body.resumed != null
            ? await api.sleepNight(
                NightRequest(
                  target: body.request.target,
                  occurred: body.occurred,
                  requestId: body.requestId,
                  sleepId: id!,
                  resumed: body.resumed!,
                ),
                token,
              )
            : id == null
            ? await api.sleepStart(body.request, token)
            : await api.sleepEnd(
                WakeRequest(
                  target: body.request.target,
                  occurred: body.occurred,
                  requestId: body.requestId,
                  sleepId: id,
                ),
                token,
              );
        if (!live) return;
        current = result.items.firstOrNull;
        history = result.history;
        sync();
        clearInputs();
        if (result.conflict) {
          message = id != null ? '这次睡眠已结束，请核对草稿和历史' : '已有入睡记录，保留原起点。请核对草稿';
          return;
        }
        await widget.repo.sleepDraft(
          widget.target,
          revision,
          remove: body.requestId,
        );
        draft = null;
        message = body.resumed != null
            ? '已补记夜醒'
            : id != null
            ? '已记录醒来'
            : '已记录入睡';
      });
    } catch (e) {
      if (!live) return;
      if (e is ApiFailure && e.code == 'network') watch!.disconnect();
      current = null;
      history = [];
      if (pausedSleep == null) clearInputs();
      verified = false;
      offline = e is ApiFailure && e.code == 'network';
      message = offline
          ? (draft == null ? '未联网，仅可暂存' : '本机草稿待核验')
          : e is ApiFailure && e.code == 'care_time' && draft != null
          ? '记录时间不在允许范围，草稿已保留。请核对设备时钟和授权时段，稍后重新核权'
          : '未能确认，请重新核权并核对记录时间';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  String local(String value) =>
      DateTime.parse(value).toLocal().toString().split('.').first;

  Iterable<Widget> notes(String id, List<NightNote> entries, int origin) sync* {
    DateTime? last;
    for (final n in entries) {
      if (n.disputed) {
        yield Text('结束时间待核对 · ${local(n.occurred)} · ${n.author}');
        continue;
      }
      if (last != null && DateTime.parse(n.occurred).isBefore(last)) {
        yield const Text('夜醒时间重叠，请与记录人核对。重叠部分只扣一次。');
      }
      final next = DateTime.parse(n.resumed);
      if (last == null || next.isAfter(last)) last = next;
      yield Text(
        '夜醒 ${local(n.occurred)} · 再次入睡 ${local(n.resumed)} · ${n.author}',
      );
    }
    if (!widget.write || draft != null) return;
    if (editing != id) {
      yield TextButton(
        onPressed: () => setState(() {
          resetNight();
          editing = id;
        }),
        child: const Text('补记夜醒'),
      );
    } else {
      yield TextField(
        controller: nightStart,
        decoration: const InputDecoration(
          labelText: '夜醒时间（本地）',
          hintText: 'YYYY-MM-DD HH:MM:SS',
        ),
      );
      yield TextField(
        controller: nightEnd,
        decoration: const InputDecoration(
          labelText: '再次入睡时间（本地）',
          hintText: 'YYYY-MM-DD HH:MM:SS',
        ),
      );
      yield FilledButton(
        onPressed: () => run('night', origin),
        child: const Text('保存夜醒与再次入睡'),
      );
    }
  }

  Iterable<Widget> totals(FinishedSleep row) sync* {
    final days = sleepMinutes(row);
    yield Text('共 ${days.values.fold<int>(0, (a, b) => a + b)} 分钟');
    for (final day in days.entries) {
      yield Text('${day.key} · ${day.value} 分钟');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!live) return const SizedBox.shrink();
    final origin = generation;
    return Scaffold(
      appBar: AppBar(
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回'),
        ),
        title: const Text('睡眠记录'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.label),
          watch!.status(),
          const Text(
            '确认入睡、记录醒来或重试只同步本次时间及署名。本家该孩子的代管人及时段内获准查看睡眠的照护人可见。离线仅暂存本机。',
          ),
          const SizedBox(height: 16),
          if (busy)
            const LinearProgressIndicator()
          else ...[
            if (message.isNotEmpty) Text(message),
            if (verified) ...[
              if (current != null) ...[
                Text('睡眠中 · 入睡于 ${local(current!.occurred)}'),
                Text('记录人 · ${current!.author}'),
                ...notes(current!.sleepId, current!.notes, origin),
              ] else
                Text(history.isEmpty ? '暂无记录' : '当前没有可见的入睡记录'),
              if (draft != null)
                Text(
                  '待核验草稿 · ${draft!.resumed != null
                      ? '夜醒至 ${local(draft!.resumed!)}'
                      : draft!.sleepId == null
                      ? '入睡'
                      : '醒来'} · ${local(draft!.occurred)}',
                ),
            ],
            if (widget.write &&
                verified &&
                current != null &&
                draft == null) ...[
              TextField(
                controller: wakeTime,
                decoration: const InputDecoration(
                  labelText: '醒来时间（本地，留空用现在）',
                  hintText: 'YYYY-MM-DD HH:MM:SS',
                ),
              ),
              FilledButton(
                onPressed: () => run('wake', origin),
                child: const Text('记录醒来'),
              ),
            ],
            if (widget.write && verified && (current == null || draft != null))
              FilledButton(
                onPressed: () => run('start', origin),
                child: Text(draft == null ? '确认现在入睡' : '按原时间重试'),
              ),
            if (widget.write && offline && draft == null)
              OutlinedButton(
                onPressed: () => run('start', origin),
                child: const Text('暂存现在入睡'),
              ),
            if (verified && draft != null)
              TextButton(
                onPressed: () => run('discard', origin),
                child: const Text('放弃本机草稿'),
              ),
            TextButton(
              onPressed: () => run('load', origin),
              child: const Text('重新核权'),
            ),
            if (widget.write && verified && current == null && draft == null)
              const Soothing(),
            if (verified && history.isNotEmpty) ...[
              const Text('已结束 · 最近 30 次以内'),
              for (final row in history) ...[
                Text('入睡 ${local(row.occurred)} · ${row.author}'),
                Text('醒来 ${local(row.ended)} · ${row.endAuthor}'),
                ...totals(row),
                ...notes(row.sleepId, row.notes, origin),
              ],
            ],
          ],
        ],
      ),
    );
  }
}
