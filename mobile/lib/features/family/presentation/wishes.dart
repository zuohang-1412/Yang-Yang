import '../../calendar.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

import 'package:uuid/uuid.dart';

import '../../identity/data/identity_repository.dart';

class WishesPage extends StatefulWidget {
  const WishesPage(
    this.repo, {
    this.family,
    this.partner,
    this.member,
    this.story,
    this.range,
    super.key,
  });
  final String? family, member, story;
  final (DateTime, DateTime)? range;
  final Profile? partner;
  final IdentityRepository repo;
  @override
  State<WishesPage> createState() => _WishesState();
}

class _WishesState extends State<WishesPage> with WidgetsBindingObserver {
  final draft = TextEditingController();
  final session = IdentityRepository.sessionRevision.value;
  WishBoard? board;
  String? relation, member;
  Timer? timer;
  int epoch = 0;
  String key = const Uuid().v4();
  bool foreground = true, busy = false;
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    draft.dispose();
    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    epoch++;
    timer?.cancel();
    draft.clear();
    setState(() {
      board = null;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
    } else {
      clear();
    }
  }

  Future<void> load({
    String? action,
    WishItem? item,
    String day = '',
    bool automatic = false,
  }) async {
    // A manual decision supersedes an in-flight poll. Its response is
    // discarded by the epoch check and the server validates day and relation.
    if (!active || (busy && automatic)) return;
    timer?.cancel();
    final previous = board;

    final ticket = ++epoch;
    final value = draft.text.trim();
    bool valid() => active && ticket == epoch;
    setState(() {
      busy = true;
      if (!automatic) board = null;
    });
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            final homes = (await api.localFamilies(token)).items;
            final family =
                widget.family ??
                (widget.member == null
                    ? (await api.myFamilies(token)).items
                          .singleWhere(
                            (h) =>
                                h.members.any((m) => m.relation == 'partner'),
                          )
                          .familyId
                    : null);
            final home = homes.singleWhere(
              (h) =>
                  (family == null || family == h.familyId) &&
                  (widget.member == null || widget.member == h.member),
            );
            final pair = await api.readWedding(
              HouseholdSelection(familyId: home.familyId),
              token,
            );
            if (!valid() ||
                (widget.partner != null &&
                    pair.partnerId != widget.partner!.yangyangId) ||
                (relation != null && relation != pair.relation)) {
              throw StateError('关系变化');
            }
            Future<WishBoard> call(String op) => api.coupleWishes(
              WishEdit(
                family: home.familyId,
                member: home.member,
                relation: pair.relation,
                action: op,
                ref: item?.ref ?? key,
                title: op == 'add' ? value : '',
                revision: (op == 'link' || op == 'unlink')
                    ? item!.privateRevision
                    : item?.revision ?? 0,
                day: op == 'plan'
                    ? day
                    : op == 'accept'
                    ? item!.proposed
                    : '',
                story: (op == 'link' || op == 'unlink') ? widget.story! : '',
              ),
              token,
            );
            if (action != null) await call(action);
            if (!valid()) throw StateError('会话变化');
            final next = await call('list');
            if (!valid()) throw StateError('会话变化');
            final confirmed =
                !automatic ||
                    previous == null ||
                    next.items.any(
                      (i) => !previous.items.any(
                        (old) =>
                            old.ref == i.ref &&
                            old.revision == i.revision &&
                            old.story == i.story &&
                            old.done == i.done &&
                            old.planned == i.planned,
                      ),
                    )
                ? await call('list')
                : next;
            return (pair.relation, confirmed, home.member);
          })
          .timeout(const Duration(seconds: 5));
      if (!valid()) return;
      relation = result.$1;
      member = result.$3;
      if (result.$2.items.any((i) => i.ref == key)) {
        draft.clear();
        key = const Uuid().v4();
      }
      setState(() {
        board = result.$2;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 5), () => load(automatic: true));
    } catch (_) {
      if (valid()) clear();
    }
  }

  Future<void> plan(WishItem i, String day) async {
    final start = DateTime.parse(day);
    final chosen = await showDatePicker(
      context: context,
      initialDate: start,
      confirmText: "发出提议",
      firstDate: start,
      lastDate: DateTime(start.year + 10, 12, 31),
    );
    if (active && chosen != null && board != null) {
      await load(
        action: 'plan',
        item: i,
        day: chosen.toIso8601String().substring(0, 10),
      );
    }
  }

  Future<void> calendar(WishItem item) async {
    final owner = await widget.repo.diaryOwner();
    if (!mounted || !active || owner == null || board == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('共享日历')),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SharedCalendar(
                repo: widget.repo,
                verify: () async =>
                    active && await widget.repo.diaryOwner() == owner,
                initiallyOpen: true,
                initialMember: member,
                initialDate: DateTime.parse(item.planned),
              ),
            ),
          ),
        ),
      ),
    );
    if (active) await load();
  }

  @override
  Widget build(BuildContext context) {
    final data = board;
    if (widget.range case final range?) {
      return Column(
        children: [
          if (data != null)
            for (final i in data.items)
              if (i.planned.isNotEmpty &&
                  !DateTime.parse(i.planned).isBefore(range.$1) &&
                  DateTime.parse(i.planned).isBefore(range.$2))
                ListTile(
                  leading: const Icon(Icons.favorite_border),
                  title: Text('约会 · ${i.title}'),
                  subtitle: Text(
                    '${i.planned} · 仅双方可见${i.done.isEmpty ? "" : " · 已实现"}',
                  ),
                ),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('共同心愿清单')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('心愿和约会仅当前伴侣双方可见。日期按北京时间，对方确认后进入共享日历，约会当天起可标记实现。'),
            TextButton(
              onPressed: busy ? null : () => load(),
              child: const Text('刷新心愿'),
            ),
            if (data == null)
              Text(busy ? '正在核对伴侣权限' : '未能核对，请联网刷新。关联需选择实现当天本人原创的私人日记。'),
            if (data != null) ...[
              if (widget.story == null) ...[
                TextField(
                  controller: draft,
                  maxLength: 80,
                  decoration: const InputDecoration(labelText: '想一起做什么？'),
                ),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () {
                          if (draft.text.trim().isNotEmpty) load(action: 'add');
                        },
                  child: const Text('加入共同心愿'),
                ),
                if (data.items.isEmpty) const Text('还没有心愿，写下第一件想一起做的事吧。'),
              ] else
                const Text('仅可关联实现当天的本人日记。关联仅自己可见，不会分享日记。'),
              for (final i in data.items)
                if (widget.story == null || i.done.isNotEmpty)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (i.planned.isNotEmpty) Text('约会 · ${i.planned}'),
                          if (i.planned.isNotEmpty && widget.story == null)
                            TextButton(
                              onPressed: busy ? null : () => calendar(i),
                              child: const Text('在共享日历查看'),
                            ),
                          if (i.done.isNotEmpty) ...[
                            Text('已实现 · ${i.done}'),
                            if (i.story.isNotEmpty)
                              Text(
                                i.story == widget.story
                                    ? '已关联这篇日记'
                                    : '已关联本人日记 #${i.story.split("-").first}',
                              ),
                            if (widget.story == null)
                              const Text('在实现当天的本人日记中选择「关联共同心愿」，仅自己可见。')
                            else if (i.story.isEmpty)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => load(action: 'link', item: i),
                                child: const Text('关联这篇日记'),
                              )
                            else if (i.story == widget.story)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => load(action: 'unlink', item: i),
                                child: const Text('解除关联'),
                              ),
                          ] else if (i.proposed.isNotEmpty) ...[
                            Text(
                              '${i.proposed} · ${i.mine ? "等待伴侣确认" : "伴侣提议"}',
                            ),
                            if (!i.mine && i.proposed.compareTo(data.day) >= 0)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => load(action: 'accept', item: i),
                                child: const Text("确认约会"),
                              ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => load(action: 'cancel', item: i),
                              child: Text(i.mine ? '撤回提议' : '拒绝提议'),
                            ),
                          ] else if (i.planned.isEmpty)
                            TextButton(
                              onPressed: busy ? null : () => plan(i, data.day),
                              child: const Text('安排约会'),
                            )
                          else ...[
                            if (i.planned.compareTo(data.day) <= 0)
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => load(action: 'finish', item: i),
                                child: const Text('标记今天实现'),
                              ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => load(action: 'cancel', item: i),
                              child: const Text('取消约会'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}
