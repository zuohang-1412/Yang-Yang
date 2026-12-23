import '../../reminders.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../app/design.dart';
import '../../../api/client.g.dart';
import '../../assistant.dart';
import '../../diary.dart';
import '../../diary_store.dart';
import '../../archive_marks.dart';
import '../data/identity_repository.dart';

class Home extends StatefulWidget {
  const Home({
    required this.profile,
    required this.created,
    required this.openAccount,
    required this.repository,
    super.key,
  });
  final Profile profile;
  final bool created;
  final VoidCallback openAccount;
  final IdentityRepository repository;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _revision = IdentityRepository.sessionRevision.value;
  Timer? _midnight;
  Timer? _poll;
  bool _verified = false;
  Set<String> _knownMarks = {};
  DateTime _now = DateTime.now();
  HomeSummary? _summary;
  bool _failed = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(_lock);
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _midnight?.cancel();
    IdentityRepository.sessionRevision.removeListener(_lock);
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else {
      _poll?.cancel();
      _midnight?.cancel();
      _lock();
    }
  }

  @override
  void didUpdateWidget(Home oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.yangyangId != widget.profile.yangyangId ||
        oldWidget.repository != widget.repository) {
      _refresh();
    }
  }

  void _lock() {
    _poll?.cancel();
    _request++;
    setState(() {
      _summary = null;
      _failed = true;
    });
  }

  Future<void> _refresh({bool polling = false}) async {
    final request = ++_request;
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _poll?.cancel();
    _midnight?.cancel();
    _midnight = Timer(tomorrow.difference(now), _refresh);
    if (!polling) {
      setState(() {
        _now = now;
        _summary = null;
        _failed = false;
        _verified = false;
      });
    }
    final id = widget.profile.yangyangId;
    final repo = widget.repository;
    bool current() =>
        mounted &&
        request == _request &&
        IdentityRepository.sessionRevision.value == _revision &&
        widget.profile.yangyangId == id;
    Future<void> publish(bool verified) async {
      final data = await homeSummary(id, now, includeRecords: verified);
      if (await repo.diaryOwner() != id) {
        if (current()) _lock();
        return;
      }
      if (current()) {
        setState(() {
          _summary = data;
          _verified = verified;
          _failed = false;
        });
      }
    }

    try {
      if (await repo.diaryOwner() != id || !current()) {
        if (current()) _lock();
        return;
      }
      if (!polling) await publish(false);
      if (!current()) return;
      var verified = false;
      try {
        final marks = ArchiveMarks(id);
        await marks.sync(repo);
        if (!current()) return;
        if (polling &&
            _verified &&
            _knownMarks.length == marks.remote.length &&
            _knownMarks.containsAll(marks.remote)) {
          return;
        }
        _knownMarks = marks.remote;
        verified = true;
      } catch (_) {
        /* Leave personal suggestions closed until verified. */
      }
      if (current() && (!polling || verified || _verified)) {
        await publish(verified);
      }
    } catch (_) {
      if (current()) _lock();
    } finally {
      if (current()) {
        void schedule() {
          _poll = Timer(const Duration(seconds: 5), () {
            if (!current()) return;
            if (ModalRoute.of(context)?.isCurrent == false) {
              schedule();
              return;
            }
            unawaited(_refresh(polling: true));
          });
        }

        schedule();
      }
    }
  }

  Future<void> _open(DiaryView view) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => Diary(initialView: view)),
    );
    if (mounted) {
      letterChanges.value++;
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final date =
        '${_now.month} 月 ${_now.day} 日   星期${"一二三四五六日"[_now.weekday - 1]}';
    final name = widget.created
        ? '你好，${profile.nickname}'
        : '欢迎回来，${profile.nickname}';
    final summary = _summary;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 56,
        title: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Row(
              children: [
                Image.asset(
                  'assets/sprout.png',
                  width: 37,
                  height: 37,
                  excludeFromSemantics: true,
                ),
                const SizedBox(width: 4),
                const Expanded(
                  child: Text(
                    '秧秧',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 23,
                      letterSpacing: 2,
                    ),
                  ),
                ),
                ReminderBell(
                  profile.yangyangId,
                  widget.repository,
                  key: ValueKey(profile.yangyangId),
                ),
                IconButton(
                  tooltip: '个人空间',
                  onPressed: widget.openAccount,
                  icon: CircleAvatar(
                    radius: 19,
                    backgroundColor: Leaf.cream,
                    child: Text(
                      profile.nickname.characters.firstOrNull ?? '我',
                      style: Leaf.title.copyWith(
                        color: Leaf.ochre,
                        fontSize: 16,
                      ),
                      maxLines: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: _HomeBar(
        open: _open,
        top: () => _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 30),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 10),
                  Landscape(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          date,
                          style: Leaf.caption.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        FractionallySizedBox(
                          widthFactor: .76,
                          child: Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Leaf.title.copyWith(fontSize: 24),
                          ),
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: () => _open(DiaryView.write),
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: const Text('私人日记'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            shape: const StadiumBorder(),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Surface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Heading('今日待办', '全部待办', () => _open(DiaryView.todos)),
                        if (summary != null)
                          Text(
                            !_verified
                                ? '记录待核对 · 待办 ${summary.todayTodos} 项'
                                : '今天记录 ${summary.todayRecords} 条 · 待办 ${summary.todayTodos} 项',
                            style: Leaf.caption,
                          ),
                        if (summary == null)
                          _status()
                        else if (summary.todos.isEmpty)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Mark(Icons.add_rounded),
                            title: const Text(
                              '今天还没有到期的待办',
                              style: Leaf.caption,
                            ),
                            onTap: () => _open(DiaryView.todos),
                          )
                        else
                          for (final item in summary.todos)
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.schedule_rounded,
                                color: Leaf.green,
                                size: 22,
                              ),
                              title: Text(
                                item.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 16),
                              ),
                              trailing: Text(
                                minuteLabel(
                                  DateTime.fromMillisecondsSinceEpoch(item.due),
                                ).substring(11),
                                style: Leaf.caption,
                              ),
                              onTap: () => _open(DiaryView.todos),
                            ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const AssistantButton(),
                  const SizedBox(height: 14),
                  Surface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Heading(
                          '最近时光',
                          '全部时光',
                          () => _open(DiaryView.history),
                        ),
                        if (summary == null)
                          _status()
                        else if (!_verified)
                          const Text('联网核对本人归档后显示最近记录')
                        else if (summary.recent.isEmpty)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Mark(
                              Icons.book_outlined,
                              tint: Leaf.cream,
                              tone: Leaf.ochre,
                            ),
                            title: const Text('写下第一篇日记', style: Leaf.caption),
                            onTap: () => _open(DiaryView.write),
                          )
                        else
                          for (final entry in summary.recent)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: ClipRRect(
                                borderRadius: BorderRadius.circular(11),
                                child: Image.asset(
                                  entry.date
                                      ? 'assets/sea.png'
                                      : 'assets/painting.png',
                                  width: 62,
                                  height: 48,
                                  fit: BoxFit.cover,
                                  excludeFromSemantics: true,
                                ),
                              ),
                              title: Text(
                                '${entry.date ? "约会" : "记事"} · ${entry.subject}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(entry.day, style: Leaf.caption),
                              onTap: () => _open(DiaryView.history),
                            ),
                      ],
                    ),
                  ),
                  const Section('家庭空间'),
                  Surface(
                    padding: 4,
                    child: Column(
                      children: [
                        for (final link in const [
                          (
                            '小家与邀请',
                            '/invitations',
                            Icons.home_outlined,
                            Leaf.mint,
                            Leaf.green,
                          ),
                          (
                            '家长与孩子',
                            '/parents',
                            Icons.family_restroom_rounded,
                            Leaf.cream,
                            Leaf.ochre,
                          ),
                          (
                            '孩子的档案',
                            '/children',
                            Icons.auto_stories_outlined,
                            Leaf.sky,
                            Leaf.lake,
                          ),
                          (
                            '照护权限',
                            '/care',
                            Icons.volunteer_activism_outlined,
                            Leaf.blush,
                            Leaf.clay,
                          ),
                        ])
                          ListTile(
                            leading: Mark(
                              link.$3,
                              tint: link.$4,
                              tone: link.$5,
                            ),
                            title: Text(link.$1),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => context.push(link.$2),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _status() => _failed
      ? TextButton(onPressed: _refresh, child: const Text('未能读取本机记录，点此重试'))
      : const Text('正在读取本机记录…', style: Leaf.caption);
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.action, this.onTap);
  final String title, action;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(title, style: Leaf.title)),
      Flexible(
        child: Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: onTap,
            label: Text(action),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              textStyle: Leaf.caption,
            ),
            iconAlignment: IconAlignment.end,
            icon: const Icon(Icons.chevron_right_rounded, size: 18),
          ),
        ),
      ),
    ],
  );
}

class _HomeBar extends StatelessWidget {
  const _HomeBar({required this.open, required this.top});
  final VoidCallback top;
  final ValueChanged<DiaryView> open;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(top: BorderSide(color: Leaf.line)),
    ),
    child: SafeArea(
      top: false,
      child: Row(
        children: [
          for (final tab in [
            ('首页', Icons.home_rounded, top),
            ('时光', Icons.history_rounded, () => open(DiaryView.history)),
            ('记一笔', Icons.add_rounded, () => open(DiaryView.write)),
            ('待办', Icons.check_box_outlined, () => open(DiaryView.todos)),
            (
              '家人',
              Icons.people_outline_rounded,
              () => context.push('/invitations'),
            ),
          ])
            Expanded(
              child: Semantics(
                selected: tab.$1 == '首页',
                button: true,
                child: InkWell(
                  onTap: tab.$3,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: 38,
                          child: tab.$1 == '记一笔'
                              ? CircleAvatar(
                                  radius: 19,
                                  backgroundColor: Leaf.green,
                                  child: Icon(tab.$2, color: Colors.white),
                                )
                              : Icon(
                                  tab.$2,
                                  color: tab.$1 == '首页'
                                      ? Leaf.green
                                      : Leaf.soft,
                                ),
                        ),
                        Text(
                          tab.$1,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: tab.$1 == '首页' ? Leaf.green : Leaf.soft,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
