import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart';
import 'goals.dart';
import 'identity/data/identity_repository.dart';

class WeekendLink extends StatelessWidget {
  const WeekendLink(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.local_library_outlined),
    title: const Text('一起安排周末'),
    subtitle: const Text('共同心愿、邀请与改期'),
    onTap: () => Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => _Page(repo, owner)),
    ),
  );
}

class _Page extends StatefulWidget {
  const _Page(this.repo, this.owner);
  final IdentityRepository repo;
  final String owner;
  @override
  State<_Page> createState() => _State();
}

class _State extends State<_Page> with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  WeekendBoard? board;
  WeekendChange? retry;
  WeekendTask? editing;
  WorkReader? peer;
  String wish = '', message = '';
  int start = 0, epoch = 0, generation = 0;
  bool foreground = true, busy = false;
  Timer? timer;
  static const campDuration = 2 * 60 * 60 * 1000;
  static const offset = Duration(hours: 8);
  DateTime local(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).add(offset);
  String stamp(int ms) => local(ms).toString().substring(0, 16);
  List<int> get slots {
    final now = DateTime.now().toUtc().add(offset);
    return [
      for (int i = 1; i <= 28; i++)
        for (final h in [10, 15])
          if (DateTime.utc(now.year, now.month, now.day + i).weekday >= 6)
            DateTime.utc(
              now.year,
              now.month,
              now.day + i,
              h,
            ).subtract(offset).millisecondsSinceEpoch,
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    IdentityRepository.receiptScope.addListener(clear);
    load();
  }

  void clear() {
    timer?.cancel();
    epoch++;
    generation++;
    setState(() {
      board = null;
      editing = null;
      peer = null;
      wish = '';
      start = 0;
      retry = null;
      busy = false;
      message = '请重新核对家庭与权限';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    clear();
    if (foreground) load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(clear);
    IdentityRepository.receiptScope.removeListener(clear);
    super.dispose();
  }

  Future<void> load([WeekendChange? command, bool poll = false]) async {
    if (!foreground ||
        busy ||
        session != IdentityRepository.sessionRevision.value) {
      return;
    }
    timer?.cancel();
    final ticket = ++epoch;
    if (!poll) {
      setState(() {
        busy = true;
        message = '';
      });
    }
    try {
      final next = await widget.repo
          .authenticatedOwner(
            widget.owner,
            (api, t) => command == null
                ? api.weekendBoard(t)
                : api.changeWeekend(command, t),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted || ticket != epoch) return;
      if (!poll ||
          (peer != null &&
              !next.choices.any(
                (p) => p.toJson().toString() == peer!.toJson().toString(),
              )) ||
          (editing != null &&
              !next.tasks.any(
                (r) =>
                    r.task == editing!.task && r.revision == editing!.revision,
              ))) {
        clear();
      }
      setState(() {
        board = next;
        message = '';
      });
      timer = Timer(const Duration(seconds: 5), () => load(null, true));
    } catch (_) {
      if (!mounted || ticket != epoch) return;
      clear();
      setState(() {
        retry = command;
        message = '暂时无法核对，请检查网络、设备信任和家人资格';
      });
    }
  }

  Widget button(String label, VoidCallback action) =>
      OutlinedButton(onPressed: busy ? null : action, child: Text(label));
  WeekendChange change(WeekendTask task, String action) => WeekendChange(
    task: task.task,
    peer: task.peer,
    wish: task.wish,
    start: action == 'move'
        ? start
        : task.proposal != 0
        ? task.proposal
        : task.start,
    revision: task.revision,
    action: action,
  );
  Widget card(WeekendTask r) {
    final pending = r.state == 'pending' || r.proposal != 0;
    final active = pending || r.state == 'accepted';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${r.peer.home}（${r.peer.family.substring(0, 8)}） · ${r.artist} 和 ${r.peer.nickname}',
            ),
            Text(
              '${r.wish} · ${const {"pending": "等待确认", "accepted": "已约好", "declined": "已拒绝", "cancelled": "已取消"}[r.state]}',
            ),
            Text(stamp(r.start)),
            if (r.wish == '露营') Text('至 ${stamp(r.start + campDuration)}'),
            if (r.proposal != 0) Text('提议改到 ${stamp(r.proposal)}，确认前保留原时间'),
            Wrap(
              spacing: 8,
              children: [
                if (r.incoming && pending) ...[
                  button(
                    r.proposal == 0 ? '接受邀请' : '同意改期',
                    () => load(change(r, 'accept')),
                  ),
                  button(
                    r.proposal == 0 ? '拒绝邀请' : '保留原时间',
                    () => load(change(r, 'decline')),
                  ),
                ],
                if (!r.incoming && !pending && active)
                  button(
                    '提议改期',
                    () => setState(() {
                      editing = r;
                      start = 0;
                      peer = r.peer;
                      wish = r.wish;
                    }),
                  ),
                if (!r.incoming && r.proposal != 0)
                  button('撤回改期，保留原时间', () => load(change(r, 'withdraw'))),
                if (active && (!r.incoming || r.state == 'accepted'))
                  button('取消整个安排', () async {
                    final ticket = generation;
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('取消整个安排？'),
                        content: const Text('双方都将取消这条共同待办。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('保留'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('确认取消'),
                          ),
                        ],
                      ),
                    );
                    if (mounted && ticket == generation && ok == true) {
                      await load(change(r, 'cancel'));
                    }
                  }),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    return Scaffold(
      appBar: AppBar(title: const Text('一起安排周末')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('北京时间 · 仅双方可见。不会附上读书笔记或私人目标。'),
            if (message.isNotEmpty) Text(message),
            if (busy) const LinearProgressIndicator(),
            button('刷新共同待办', load),
            if (retry != null) button('按原请求重试', () => load(retry)),
            if (data != null) ...[
              if (editing == null) ...[
                if (data.tasks.isEmpty) const Text('还没有共同待办'),
                for (final r in data.tasks) card(r),
                if (data.choices.isNotEmpty) ...[
                  const Text('选一个共同心愿'),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final w in ['去图书馆', '去公园', '一起骑车', '露营'])
                        ChoiceChip(
                          label: Text(w),
                          selected: wish == w,
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                  wish = w;
                                  start = 0;
                                  peer = null;
                                }),
                        ),
                    ],
                  ),
                  if (wish.isNotEmpty)
                    for (final p in data.choices)
                      button(
                        '${p.home}（${p.family.substring(0, 8)}） · ${p.nickname} · ${p.publicId}',
                        () => setState(() {
                          peer = p;
                          start = 0;
                        }),
                      ),
                ],
              ],
              if (peer != null && wish.isNotEmpty) ...[
                Text('和${peer!.nickname}一起选时间 · $wish · 选未来四周的周末'),
                if (start != 0) ...[
                  Text(
                    '${peer!.home}（${peer!.family.substring(0, 8)}） · ${peer!.nickname} · ${peer!.publicId}\n$wish · ${stamp(start)}',
                  ),
                  if (wish == '露营') ...[
                    Text('至 ${stamp(start + campDuration)} · 两小时'),
                    Goals.compare(widget.repo, widget.owner, (
                      start,
                      start + campDuration,
                    ), key: ValueKey((peer!.authorization, start, generation))),
                  ],
                  button(
                    editing == null ? '确认邀请' : '发送改期提议',
                    () => load(
                      editing == null
                          ? WeekendChange(
                              task: const Uuid().v4(),
                              peer: peer!,
                              wish: wish,
                              start: start,
                              revision: 0,
                              action: 'invite',
                            )
                          : change(editing!, 'move'),
                    ),
                  ),
                ],
                if (editing != null) button('放弃改期', load),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final ms in slots)
                      if (ms != editing?.start)
                        button(stamp(ms), () => setState(() => start = ms)),
                  ],
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
