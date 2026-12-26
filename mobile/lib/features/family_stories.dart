import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../api/client.g.dart'
    show StoryItem, StoryBoard, StoryAction, StoryTarget;
import 'identity/data/identity_repository.dart';

String storyToday(DateTime instant) => instant
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .split('T')
    .first;

class FamilyStories extends StatefulWidget {
  const FamilyStories(this.repo, this.owner, {super.key});
  final IdentityRepository repo;
  final String owner;
  @override
  State<FamilyStories> createState() => _StoriesState();
}

class _StoriesState extends State<FamilyStories> with WidgetsBindingObserver {
  final day = TextEditingController(text: storyToday(DateTime.now()));
  final quote = TextEditingController();
  late final Timer timer;
  StoryBoard? board;
  StoryTarget? choice;
  String? error, writing;
  StoryAction? pending;
  bool busy = false, locked = false;
  String event = const Uuid().v4();
  bool get active => mounted && !locked;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(lock);
    IdentityRepository.receiptScope.addListener(lock);
    timer = Timer.periodic(const Duration(seconds: 10), (_) => load());
    load();
  }

  void lock() {
    if (active) setState(() => locked = true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) lock();
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    IdentityRepository.sessionRevision.removeListener(lock);
    IdentityRepository.receiptScope.removeListener(lock);
    day.dispose();
    quote.dispose();
    super.dispose();
  }

  void reset() {
    choice = null;
    writing = null;
    pending = null;
    quote.clear();
    event = const Uuid().v4();
  }

  Future<void> load([StoryAction? action]) async {
    if (!active || busy) return;
    setState(() => busy = true);
    try {
      if (action != null) {
        await widget.repo.authenticatedOwner(
          widget.owner,
          (api, t) => api.changeStory(action, t),
        );
        if (!active) return;
        reset();
      }
      final next = await widget.repo.authenticatedOwner(
        widget.owner,
        (api, t) => api.familyStories(t),
      );
      if (!active) return;
      if (choice != null &&
              !next.targets.any((x) => x.ticket == choice!.ticket) ||
          writing != null &&
              !next.items.any(
                (x) => x.event == writing && !x.closed && x.mine.isEmpty,
              ) ||
          pending != null &&
              !next.items.any((x) => x.event == pending!.event && !x.closed)) {
        reset();
      }
      board = next;
      error = null;
    } catch (_) {
      if (!active) return;
      board = null;
      pending = null;
      error = '请联网刷新，核对「我的设备」已开通同步和家庭权限。';
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Widget button(String label, VoidCallback action) =>
      TextButton(onPressed: busy ? null : action, child: Text(label));
  Widget editor(String? id) => Column(
    children: [
      if (id == null)
        TextField(
          controller: day,
          enabled: !busy,
          decoration: const InputDecoration(labelText: '发生日期（北京时间，年-月-日）'),
        ),
      TextField(
        controller: quote,
        enabled: !busy,
        maxLength: 280,
        decoration: const InputDecoration(labelText: '孩子原话'),
      ),
      button(id == null ? '仅自己保存' : '保存我的版本', () {
        final date = DateTime.tryParse(day.text);
        if (quote.text.trim().isEmpty) {
          setState(() => error = '请填孩子原话');
          return;
        }
        if (id == null &&
            (date == null ||
                day.text.compareTo(storyToday(DateTime.now())) > 0 ||
                date.toString().split(' ').first != day.text)) {
          setState(() => error = '请按年-月-日填写实际日期');
          return;
        }
        load(
          StoryAction(
            event: id ?? event,
            action: id == null ? 'create' : 'write',
            target: choice?.ticket ?? '',
            day: id == null ? day.text : '',
            quote: quote.text.trim(),
          ),
        );
      }),
      button('取消填写', () => setState(reset)),
    ],
  );
  Widget item(StoryItem s) {
    final t = s.target;
    final author = s.primary ? t.parent : t.elder;
    final peer = s.primary ? t.elder : t.parent;
    final action = pending?.event == s.event ? pending?.action : null;
    Widget ask(String label, String kind) => button(
      label,
      () => setState(() => pending = StoryAction(event: s.event, action: kind)),
    );
    return Column(
      key: ValueKey(s.event),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text('${t.family} · ${s.day} · 说话人 ${t.child}'),
        if (s.invited) Text(s.primary ? '已邀请 $peer' : '$peer 邀请你补写，保存后仅自己可见'),
        if (s.closed)
          const Text('我的版本已撤回')
        else if (s.mine.isNotEmpty) ...[
          Text('记录人 $author · ${s.shared ? "已分享给 $peer" : "仅自己可见"}'),
          Text('「${s.mine}」'),
          if (action != null) ...[
            Text(switch (action) {
              'invite' => '邀请 $peer 补写这一天的事，只告知人物和日期，不发送原话。',
              'share' =>
                '只发给 $peer\n${s.day} · ${t.child}说「${s.mine}」\n记录人 $author',
              _ => '永久撤回自己的原话，对方的版本保留。',
            }),
            button(switch (action) {
              'invite' => '确认邀请',
              'share' => '确认分享',
              _ => '确认撤回',
            }, () => load(pending)),
            button('取消', () => setState(() => pending = null)),
          ] else if (choice == null && writing == null && pending == null) ...[
            if (!s.invited)
              ask('邀请补写', 'invite')
            else if (!s.shared)
              ask('只分享这一篇', 'share'),
            ask('撤回我的版本', 'withdraw'),
          ],
        ] else if (writing == s.event)
          editor(s.event)
        else if (choice == null && writing == null && pending == null)
          button('补写我的版本', () => setState(() => writing = s.event)),
        if (s.received.isNotEmpty) ...[
          Text('收到的版本 · 记录人 ${s.source} · 仅双方可见'),
          Text('「${s.received}」'),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('同一天的两种讲法')),
    body: !active
        ? const Center(child: Text('已锁定，请返回重新进入'))
        : SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('主要代管家长选一位已确认的长辈。原话在线保存，双方各自决定是否分享。'),
                button('刷新', () => load()),
                if (error != null) Text(error!),
                if (board != null) ...[
                  if (board!.targets.isEmpty && board!.items.isEmpty)
                    const Text('还没有可邀请的长辈或收到的邀请。'),
                  if (writing == null && pending == null)
                    for (final t in board!.targets)
                      if (choice == null || choice!.ticket == t.ticket) ...[
                        Text(
                          '${t.family} · ${t.child}\n${t.parent} 和 ${t.elder}',
                        ),
                        if (choice == null)
                          button('选择孩子和家人', () => setState(() => choice = t))
                        else
                          editor(null),
                      ],
                  for (final row in board!.items) item(row),
                ],
              ],
            ),
          ),
  );
}
