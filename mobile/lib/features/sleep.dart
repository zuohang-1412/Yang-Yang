import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import '../api/transport.dart';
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
  SleepRequest? draft;
  SleepEntry? current;
  String message = '';
  bool verified = false, offline = false;
  Timer? expiry;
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
    if (end != null) expiry = Timer(end.difference(DateTime.now()), close);
    run('load');
  }

  void close() {
    if (!mounted || closed) return;
    setState(() => closed = true);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) close();
  }

  @override
  void dispose() {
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
        final body =
            draft ??
            SleepRequest(
              target: widget.target,
              occurred: DateTime.now().toUtc().toIso8601String(),
              requestId: const Uuid().v4(),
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
        final result = await api.sleepStart(body, token);
        if (!live) return;
        current = result.items.single;
        if (result.conflict) {
          message = '已有入睡记录，保留原起点。请核对草稿';
          return;
        }
        await widget.repo.sleepDraft(
          widget.target,
          revision,
          remove: body.requestId,
        );
        draft = null;
        message = '已记录入睡';
      });
    } catch (e) {
      if (!live) return;
      current = null;
      verified = false;
      offline = e is ApiFailure && e.code == 'network';
      message = offline
          ? (draft == null ? '未联网，仅可暂存' : '本机草稿待核验')
          : '未能确认，请重新核权并核对入睡时间';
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
                const Text('当前没有可见的入睡记录'),
              if (draft != null) Text('待核验草稿 · ${local(draft!.occurred)}'),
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
          ],
        ],
      ),
    );
  }
}
