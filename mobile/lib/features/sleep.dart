import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
import 'care/data/shift_watch.dart';
import 'identity/data/identity_repository.dart';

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
  SleepDraft? draft;
  List<FinishedSleep> history = [];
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
      revision == IdentityRepository.sessionRevision.value &&
      scope == IdentityRepository.receiptScope.value &&
      !(widget.endsAt?.isBefore(DateTime.now()) ?? false);

  @override
  void initState() {
    super.initState();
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
              wakeTime.clear();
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
    for (final row in history) ...[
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
            wakeTime.clear();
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
        final body =
            draft ??
            SleepDraft(
              SleepRequest(
                target: widget.target,
                occurred: time.toUtc().toIso8601String(),
                requestId: const Uuid().v4(),
              ),
              waking ? current!.sleepId : null,
            );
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
        final id = body.sleepId;
        final result = id == null
            ? await api.sleepStart(body.request, token)
            : await api.sleepEnd(
                WakeRequest(
                  target: widget.target,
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
        wakeTime.clear();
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
        message = id != null ? '已记录醒来' : '已记录入睡';
      });
    } catch (e) {
      if (!live) return;
      if (e is ApiFailure && e.code == 'network') watch!.disconnect();
      current = null;
      history = [];
      if (pausedSleep == null) wakeTime.clear();
      verified = false;
      offline = e is ApiFailure && e.code == 'network';
      message = offline
          ? (draft == null ? '未联网，仅可暂存' : '本机草稿待核验')
          : '未能确认，请重新核权并核对记录时间';
    } finally {
      if (live) setState(() => busy = false);
    }
  }

  String local(String value) =>
      DateTime.parse(value).toLocal().toString().split('.').first;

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
              ] else
                Text(history.isEmpty ? '暂无记录' : '当前没有可见的入睡记录'),
              if (draft != null)
                Text(
                  '待核验草稿 · ${draft!.sleepId == null ? '入睡' : '醒来'} · ${local(draft!.occurred)}',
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
            if (verified && history.isNotEmpty) ...[
              const Text('已结束 · 最近 30 次以内'),
              for (final row in history) ...[
                Text('入睡 ${local(row.occurred)} · ${row.author}'),
                Text('醒来 ${local(row.ended)} · ${row.endAuthor}'),
                Text(
                  '共 ${DateTime.parse(row.ended).difference(DateTime.parse(row.occurred)).inMinutes} 分钟',
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }
}
